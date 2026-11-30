// FS13 account service: the server side of Robust Toolbox's authentication protocol, so an
// OpenDream (or any Robust) server whose auth.server points here verifies players against
// this database and nobody else's. One process, one file, two possible stores (SQLite or
// the game's MariaDB). The HTTP contract is the one the Space Station 14 launcher and the
// engine already speak:
//
//   POST /api/auth/authenticate   launcher / FS13.Login sign in       -> token
//   POST /api/auth/register       create an account (REGISTRATION open)
//   POST /api/auth/refresh        new token before the old one expires
//   POST /api/auth/logout         drop a token
//   GET  /api/auth/ping           is this token still good?            (Authorization: SS14Auth <token>)
//   POST /api/session/join        the client announces a connection    (Authorization: SS14Auth <token>)
//   GET  /api/session/hasJoined   the game server verifies it          ?hash=..&userId=..
//   GET  /api/query/name          look up an account by name
//   GET  /api/query/userid        look up an account by id
//
// Run:    FS13.Auth serve [--config <path>]          (scripts/auth-server.ps1 does this)
// Admin:  FS13.Auth add|passwd|lock|unlock|list|show ...  (scripts/auth-admin.ps1)

using System.Collections.Concurrent;
using System.Data.Common;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;
using MySqlConnector;

var configPath = Cli.Value(args, "--config") ?? AuthConfig.FindDefaultPath();
var config = AuthConfig.Load(configPath);
var store = new AccountStore(config);
store.EnsureSchema();

var command = args.FirstOrDefault(a => !a.StartsWith("--") && !Cli.IsValueOf(args, a)) ?? "serve";
if (command != "serve")
    return Admin.Run(command, args, store);

var builder = WebApplication.CreateBuilder(new WebApplicationOptions { Args = Array.Empty<string>() });
builder.WebHost.UseUrls(config.Listen);
builder.Logging.ClearProviders();
builder.Logging.AddSimpleConsole(o => { o.SingleLine = true; o.TimestampFormat = "yyyy-MM-dd HH:mm:ss "; });
builder.Logging.AddFilter("Microsoft", LogLevel.Warning);

var app = builder.Build();
var log = app.Logger;
var joins = new PendingJoins();
var limiter = new RateLimiter(config.RateLimit, TimeSpan.FromMinutes(10));

app.MapGet("/", () => Results.Text("FS13 account service"));

// ---- launcher-facing: accounts and tokens ----

app.MapPost("/api/auth/authenticate", (AuthenticateRequest req, HttpContext ctx) => {
    var ip = ClientIp(ctx);
    if (!limiter.Allowed(ip))
        return Results.StatusCode(StatusCodes.Status429TooManyRequests);
    if ((req.Username is null) == (req.UserId is null) || string.IsNullOrEmpty(req.Password))
        return Results.BadRequest();

    var account = req.Username is not null ? store.FindByName(req.Username) : store.FindById(req.UserId!.Value);
    if (account is null || !Passwords.Verify(req.Password, account.PasswordHash)) {
        limiter.Failed(ip);
        log.LogInformation("Sign-in refused for {Name} from {Ip}", req.Username ?? req.UserId!.ToString(), ip);
        return Results.Json(new AuthenticateDenyResponse(["Invalid login credentials."], "InvalidCredentials"), statusCode: 401);
    }
    if (account.Locked) {
        log.LogInformation("Sign-in refused for locked account {Name} from {Ip}", account.Username, ip);
        return Results.Json(new AuthenticateDenyResponse(["Account locked by administrator."], "AccountLocked"), statusCode: 401);
    }

    var (token, expires) = store.CreateSession(account.UserId, config.TokenLifetime);
    log.LogInformation("{Name} signed in from {Ip}", account.Username, ip);
    return Results.Json(new AuthenticateResponse(token, account.Username, account.UserId, expires));
});

app.MapPost("/api/auth/register", (RegisterRequest req, HttpContext ctx) => {
    var ip = ClientIp(ctx);
    if (!config.RegistrationOpen)
        return Results.Json(new RegisterResponseError(["Registration is closed on this server. Ask an administrator for an account."]), statusCode: 422);
    if (!limiter.Allowed(ip))
        return Results.StatusCode(StatusCodes.Status429TooManyRequests);

    var problems = new List<string>();
    if (!Accounts.ValidUsername(req.Username, out var why))
        problems.Add(why);
    if (string.IsNullOrEmpty(req.Password) || req.Password.Length < Accounts.MinPasswordLength)
        problems.Add($"Password must be at least {Accounts.MinPasswordLength} characters.");
    if (problems.Count == 0 && store.FindByName(req.Username!) is not null)
        problems.Add("That username is taken.");
    if (problems.Count > 0) {
        limiter.Failed(ip);
        return Results.Json(new RegisterResponseError(problems.ToArray()), statusCode: 422);
    }

    var account = store.Create(req.Username!, Passwords.Hash(req.Password!), req.Email);
    log.LogInformation("Registered {Name} ({Id}) from {Ip}", account.Username, account.UserId, ip);
    return Results.Json(new RegisterResponse("Registered"));
});

app.MapPost("/api/auth/refresh", (RefreshRequest req) => {
    if (string.IsNullOrEmpty(req.Token))
        return Results.BadRequest();
    var session = store.FindSession(req.Token);
    if (session is null)
        return Results.StatusCode(401);

    store.DeleteSession(req.Token);
    var (token, expires) = store.CreateSession(session.UserId, config.TokenLifetime);
    return Results.Json(new RefreshResponse(expires, token));
});

app.MapPost("/api/auth/logout", (LogoutRequest req) => {
    if (string.IsNullOrEmpty(req.Token))
        return Results.BadRequest();
    store.DeleteSession(req.Token);
    return Results.Ok();
});

app.MapGet("/api/auth/ping", (HttpContext ctx) => {
    var account = Authenticated(ctx, store);
    return account is null ? Results.StatusCode(401) : Results.Text($"Hi, {account.Username}");
});

// ---- engine-facing: one connection = one join hash, checked once by the game server ----

app.MapPost("/api/session/join", (JoinRequest req, HttpContext ctx) => {
    var account = Authenticated(ctx, store);
    if (account is null)
        return Results.StatusCode(401);
    if (!Base64.TryDecode(req.Hash, out var hash) || hash.Length != 32)
        return Results.BadRequest();
    if (!joins.Add(account.UserId, hash))
        return Results.BadRequest();
    return Results.NoContent();
});

app.MapGet("/api/session/hasJoined", (string? hash, Guid? userId) => {
    if (userId is null || !Base64.TryDecode(hash, out var hashBytes) || hashBytes.Length != 32)
        return Results.BadRequest();
    var account = store.FindById(userId.Value);
    if (account is null || account.Locked || !joins.Take(userId.Value, hashBytes)) {
        log.LogInformation("hasJoined: no pending join for {Id}", userId);
        return Results.Json(new HasJoinedResponse(false, null, null));
    }

    log.LogInformation("{Name} joined a server", account.Username);
    return Results.Json(new HasJoinedResponse(true, account.ToQueryResponse(), new HasJoinedConnectionData([], 0.5f)));
});

// ---- lookups (bans, admin tools) ----

app.MapGet("/api/query/name", (string? name) => {
    var account = name is null ? null : store.FindByName(name);
    return account is null ? Results.NotFound() : Results.Json(account.ToQueryResponse());
});

app.MapGet("/api/query/userid", (Guid? userId) => {
    var account = userId is null ? null : store.FindById(userId.Value);
    return account is null ? Results.NotFound() : Results.Json(account.ToQueryResponse());
});

log.LogInformation("FS13 account service listening on {Listen}; public address {Public}; store {Store}; registration {Reg}; {Count} accounts",
    config.Listen, config.PublicUrl, config.StoreDescription, config.RegistrationOpen ? "open" : "closed", store.Count());
app.Run();
return 0;

static string ClientIp(HttpContext ctx) =>
    ctx.Request.Headers["X-Forwarded-For"].FirstOrDefault()?.Split(',')[0].Trim()
    ?? ctx.Connection.RemoteIpAddress?.ToString() ?? "?";

/// <summary>The account behind an "Authorization: SS14Auth token" header, or null.</summary>
static Account? Authenticated(HttpContext ctx, AccountStore store) {
    var header = ctx.Request.Headers.Authorization.FirstOrDefault();
    if (header is null || !header.StartsWith("SS14Auth ", StringComparison.Ordinal))
        return null;
    var session = store.FindSession(header["SS14Auth ".Length..].Trim());
    if (session is null)
        return null;
    var account = store.FindById(session.UserId);
    return account is { Locked: false } ? account : null;
}

// ---------------------------------------------------------------------------------------------
// wire records (System.Text.Json writes them camelCase, which is what the launcher and engine read)

sealed record AuthenticateRequest(string? Username, Guid? UserId, string? Password, string? TfaCode);
sealed record AuthenticateResponse(string Token, string Username, Guid UserId, DateTimeOffset ExpireTime);
sealed record AuthenticateDenyResponse(string[] Errors, string Code);
sealed record RegisterRequest(string? Username, string? Email, string? Password);
sealed record RegisterResponse(string Status);
sealed record RegisterResponseError(string[] Errors);
sealed record RefreshRequest(string? Token);
sealed record RefreshResponse(DateTimeOffset ExpireTime, string NewToken);
sealed record LogoutRequest(string? Token);
sealed record JoinRequest(string? Hash, string? Hwid);
sealed record QueryUserResponse(string UserName, Guid UserId, string? PatronTier, DateTimeOffset CreatedTime);
sealed record HasJoinedConnectionData(string[] Hwids, float Trust);
sealed record HasJoinedResponse(bool IsValid, QueryUserResponse? UserData, HasJoinedConnectionData? ConnectionData);

// ---------------------------------------------------------------------------------------------

sealed record Account(Guid UserId, string Username, string PasswordHash, DateTimeOffset Created, bool Locked, string? Email) {
    public QueryUserResponse ToQueryResponse() => new(Username, UserId, null, Created);
}

sealed record Session(Guid UserId, DateTimeOffset Expires);

static class Accounts {
    public const int MinPasswordLength = 8;
    private static readonly Regex Name = new("^[A-Za-z0-9_]{3,32}$", RegexOptions.Compiled);

    /// <summary>Same alphabet the engine accepts (A-Z, 0-9, underscore), 3 to 32 characters.</summary>
    public static bool ValidUsername(string? name, out string why) {
        if (string.IsNullOrEmpty(name)) { why = "Username can't be empty."; return false; }
        if (name.Length > 32) { why = "Username is too long (32 characters at most)."; return false; }
        if (!Name.IsMatch(name)) { why = "Username: 3 to 32 characters, only A-Z, 0-9 and underscores."; return false; }
        why = "";
        return true;
    }
}

static class Passwords {
    private const int Iterations = 600_000;

    public static string Hash(string password) {
        var salt = RandomNumberGenerator.GetBytes(16);
        var hash = Rfc2898DeriveBytes.Pbkdf2(password, salt, Iterations, HashAlgorithmName.SHA256, 32);
        return $"pbkdf2-sha256${Iterations}${Convert.ToBase64String(salt)}${Convert.ToBase64String(hash)}";
    }

    public static bool Verify(string password, string stored) {
        var parts = stored.Split('$');
        if (parts.Length != 4 || parts[0] != "pbkdf2-sha256" || !int.TryParse(parts[1], out var iterations))
            return false;
        var salt = Convert.FromBase64String(parts[2]);
        var expected = Convert.FromBase64String(parts[3]);
        var actual = Rfc2898DeriveBytes.Pbkdf2(password, salt, iterations, HashAlgorithmName.SHA256, expected.Length);
        return CryptographicOperations.FixedTimeEquals(actual, expected);
    }

    public static string Generate() {
        const string alphabet = "abcdefghijkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789";
        return string.Create(16, alphabet, (span, a) => { for (var i = 0; i < span.Length; i++) span[i] = a[RandomNumberGenerator.GetInt32(a.Length)]; });
    }
}

static class Base64 {
    /// <summary>Standard or url-safe Base64, padded or not: the client posts the first form, the server queries with the second.</summary>
    public static bool TryDecode(string? text, out byte[] bytes) {
        bytes = [];
        if (string.IsNullOrEmpty(text))
            return false;
        var s = text.Replace('-', '+').Replace('_', '/');
        s = s.PadRight(s.Length + (4 - s.Length % 4) % 4, '=');
        try { bytes = Convert.FromBase64String(s); return true; }
        catch (FormatException) { return false; }
    }

    public static string UrlEncode(byte[] bytes) =>
        Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
}

/// <summary>Join hashes announced by clients, waiting at most 20 seconds for the game server to ask about them.</summary>
sealed class PendingJoins {
    private static readonly TimeSpan Lifetime = TimeSpan.FromSeconds(20);
    private readonly ConcurrentDictionary<Guid, List<(byte[] Hash, DateTime Expires)>> _pending = new();

    public bool Add(Guid user, byte[] hash) {
        var list = _pending.GetOrAdd(user, _ => []);
        lock (list) {
            list.RemoveAll(e => e.Expires < DateTime.UtcNow);
            if (list.Any(e => e.Hash.AsSpan().SequenceEqual(hash)))
                return false;
            list.Add((hash, DateTime.UtcNow + Lifetime));
            return true;
        }
    }

    public bool Take(Guid user, byte[] hash) {
        if (!_pending.TryGetValue(user, out var list))
            return false;
        lock (list) {
            list.RemoveAll(e => e.Expires < DateTime.UtcNow);
            var index = list.FindIndex(e => e.Hash.AsSpan().SequenceEqual(hash));
            if (index < 0)
                return false;
            list.RemoveAt(index);
            return true;
        }
    }
}

/// <summary>Failed sign-ins and registrations per address inside a sliding window.</summary>
sealed class RateLimiter(int limit, TimeSpan window) {
    private readonly ConcurrentDictionary<string, (int Count, DateTime Since)> _failures = new();

    public bool Allowed(string ip) {
        if (!_failures.TryGetValue(ip, out var entry))
            return true;
        if (DateTime.UtcNow - entry.Since > window) {
            _failures.TryRemove(ip, out _);
            return true;
        }
        return entry.Count < limit;
    }

    public void Failed(string ip) =>
        _failures.AddOrUpdate(ip, _ => (1, DateTime.UtcNow),
            (_, e) => DateTime.UtcNow - e.Since > window ? (1, DateTime.UtcNow) : (e.Count + 1, e.Since));
}

// ---------------------------------------------------------------------------------------------

sealed class AuthConfig {
    public string Listen { get; private set; } = "http://0.0.0.0:5580";
    public string PublicUrl { get; private set; } = "http://127.0.0.1:5580/";
    public string Store { get; private set; } = "sqlite";
    public string SqlitePath { get; private set; } = "data/auth/accounts.db";
    public string DbAddress { get; private set; } = "127.0.0.1";
    public int DbPort { get; private set; } = 3306;
    public string DbDatabase { get; private set; } = "fs13_auth";
    public string DbLogin { get; private set; } = "fs13_auth";
    public string DbPassword { get; private set; } = "";
    public bool RegistrationOpen { get; private set; } = true;
    public TimeSpan TokenLifetime { get; private set; } = TimeSpan.FromDays(30);
    public int RateLimit { get; private set; } = 20;
    public string RootDir { get; private set; } = Directory.GetCurrentDirectory();

    public string StoreDescription => Store == "mariadb" ? $"mariadb {DbLogin}@{DbAddress}:{DbPort}/{DbDatabase}" : $"sqlite {SqlitePath}";

    /// <summary>config/authconfig.txt of the repository this program was built in, or of the current directory.</summary>
    public static string FindDefaultPath() {
        var env = Environment.GetEnvironmentVariable("FS13_AUTH_CONFIG");
        if (!string.IsNullOrEmpty(env))
            return env;
        foreach (var start in new[] { Directory.GetCurrentDirectory(), AppContext.BaseDirectory }) {
            var dir = new DirectoryInfo(start);
            while (dir is not null) {
                var candidate = Path.Combine(dir.FullName, "config", "authconfig.txt");
                if (File.Exists(candidate))
                    return candidate;
                dir = dir.Parent;
            }
        }
        throw new InvalidOperationException("No config/authconfig.txt found above the current directory or the program; pass --config <path> (see config/example/authconfig.txt).");
    }

    public static AuthConfig Load(string path) {
        var cfg = new AuthConfig();
        var full = Path.GetFullPath(path);
        cfg.RootDir = Path.GetDirectoryName(Path.GetDirectoryName(full)!) ?? Directory.GetCurrentDirectory();
        foreach (var raw in File.ReadAllLines(full)) {
            var line = raw.Trim();
            if (line.Length == 0 || line[0] == '#')
                continue;
            var split = line.IndexOfAny([' ', '\t']);
            var key = split < 0 ? line : line[..split];
            var value = split < 0 ? "" : line[(split + 1)..].Trim();
            switch (key.ToUpperInvariant()) {
                case "LISTEN": cfg.Listen = value; break;
                case "PUBLIC_URL": cfg.PublicUrl = value.EndsWith('/') ? value : value + "/"; break;
                case "STORE": {
                    var parts = value.Split([' ', '\t'], 2, StringSplitOptions.RemoveEmptyEntries);
                    cfg.Store = parts[0].ToLowerInvariant();
                    if (cfg.Store == "sqlite" && parts.Length > 1)
                        cfg.SqlitePath = parts[1].Trim();
                    break;
                }
                case "DB_ADDRESS": cfg.DbAddress = value; break;
                case "DB_PORT": cfg.DbPort = int.Parse(value); break;
                case "DB_DATABASE": cfg.DbDatabase = value; break;
                case "DB_LOGIN": cfg.DbLogin = value; break;
                case "DB_PASSWORD": cfg.DbPassword = value; break;
                case "REGISTRATION": cfg.RegistrationOpen = value.Equals("open", StringComparison.OrdinalIgnoreCase); break;
                case "TOKEN_DAYS": cfg.TokenLifetime = TimeSpan.FromDays(double.Parse(value)); break;
                case "RATE_LIMIT": cfg.RateLimit = int.Parse(value); break;
                default: Console.Error.WriteLine($"authconfig: unknown key {key} ignored"); break;
            }
        }
        if (cfg.Store is not ("sqlite" or "mariadb"))
            throw new InvalidOperationException($"authconfig: STORE must be 'sqlite <file>' or 'mariadb', not '{cfg.Store}'");
        return cfg;
    }
}

/// <summary>Accounts and login sessions, in SQLite or MariaDB through plain ADO.NET and one portable SQL dialect.</summary>
sealed class AccountStore(AuthConfig cfg) {
    private DbConnection Open() {
        DbConnection connection;
        if (cfg.Store == "mariadb") {
            connection = new MySqlConnection($"Server={cfg.DbAddress};Port={cfg.DbPort};Database={cfg.DbDatabase};User ID={cfg.DbLogin};Password={cfg.DbPassword};");
        } else {
            var file = Path.IsPathRooted(cfg.SqlitePath) ? cfg.SqlitePath : Path.Combine(cfg.RootDir, cfg.SqlitePath);
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            connection = new SqliteConnection($"Data Source={file}");
        }
        connection.Open();
        return connection;
    }

    private static DbCommand Command(DbConnection connection, string sql, params (string Name, object? Value)[] parameters) {
        var command = connection.CreateCommand();
        command.CommandText = sql;
        foreach (var (name, value) in parameters) {
            var p = command.CreateParameter();
            p.ParameterName = name;
            p.Value = value ?? DBNull.Value;
            command.Parameters.Add(p);
        }
        return command;
    }

    public void EnsureSchema() {
        using var c = Open();
        foreach (var sql in new[] {
            "CREATE TABLE IF NOT EXISTS accounts (user_id CHAR(36) NOT NULL PRIMARY KEY, username VARCHAR(32) NOT NULL, username_lower VARCHAR(32) NOT NULL UNIQUE, password_hash VARCHAR(255) NOT NULL, created_utc VARCHAR(40) NOT NULL, locked INT NOT NULL DEFAULT 0, email VARCHAR(255) NULL)",
            "CREATE TABLE IF NOT EXISTS sessions (token_hash CHAR(64) NOT NULL PRIMARY KEY, user_id CHAR(36) NOT NULL, expires_utc VARCHAR(40) NOT NULL, created_utc VARCHAR(40) NOT NULL)",
            "CREATE INDEX IF NOT EXISTS sessions_user ON sessions (user_id)",
        })
            Command(c, sql).ExecuteNonQuery();
    }

    public int Count() {
        using var c = Open();
        return Convert.ToInt32(Command(c, "SELECT COUNT(*) FROM accounts").ExecuteScalar());
    }

    public Account? FindByName(string name) => FindWhere("username_lower = @v", name.ToLowerInvariant());
    public Account? FindById(Guid id) => FindWhere("user_id = @v", id.ToString());

    private Account? FindWhere(string where, string value) {
        using var c = Open();
        using var reader = Command(c, $"SELECT user_id, username, password_hash, created_utc, locked, email FROM accounts WHERE {where}", ("@v", value)).ExecuteReader();
        return reader.Read() ? Read(reader) : null;
    }

    private static Account Read(DbDataReader r) => new(
        Guid.Parse(r.GetString(0)), r.GetString(1), r.GetString(2),
        DateTimeOffset.Parse(r.GetString(3), null, System.Globalization.DateTimeStyles.RoundtripKind),
        Convert.ToInt32(r.GetValue(4)) != 0, r.IsDBNull(5) ? null : r.GetString(5));

    public List<Account> List() {
        using var c = Open();
        using var reader = Command(c, "SELECT user_id, username, password_hash, created_utc, locked, email FROM accounts ORDER BY username_lower").ExecuteReader();
        var list = new List<Account>();
        while (reader.Read())
            list.Add(Read(reader));
        return list;
    }

    public Account Create(string username, string passwordHash, string? email) {
        var account = new Account(Guid.NewGuid(), username, passwordHash, DateTimeOffset.UtcNow, false, string.IsNullOrWhiteSpace(email) ? null : email.Trim());
        using var c = Open();
        Command(c, "INSERT INTO accounts (user_id, username, username_lower, password_hash, created_utc, locked, email) VALUES (@id, @name, @lower, @hash, @created, 0, @email)",
            ("@id", account.UserId.ToString()), ("@name", username), ("@lower", username.ToLowerInvariant()), ("@hash", passwordHash),
            ("@created", account.Created.ToString("O")), ("@email", account.Email)).ExecuteNonQuery();
        return account;
    }

    public void SetPassword(Guid user, string passwordHash) {
        using var c = Open();
        Command(c, "UPDATE accounts SET password_hash = @hash WHERE user_id = @id", ("@hash", passwordHash), ("@id", user.ToString())).ExecuteNonQuery();
        Command(c, "DELETE FROM sessions WHERE user_id = @id", ("@id", user.ToString())).ExecuteNonQuery();
    }

    public void SetLocked(Guid user, bool locked) {
        using var c = Open();
        Command(c, "UPDATE accounts SET locked = @locked WHERE user_id = @id", ("@locked", locked ? 1 : 0), ("@id", user.ToString())).ExecuteNonQuery();
        if (locked)
            Command(c, "DELETE FROM sessions WHERE user_id = @id", ("@id", user.ToString())).ExecuteNonQuery();
    }

    /// <summary>A fresh login token for the account; only its SHA-256 is stored.</summary>
    public (string Token, DateTimeOffset Expires) CreateSession(Guid user, TimeSpan lifetime) {
        var token = Base64.UrlEncode(RandomNumberGenerator.GetBytes(32));
        var expires = DateTimeOffset.UtcNow + lifetime;
        using var c = Open();
        Command(c, "DELETE FROM sessions WHERE expires_utc < @now", ("@now", DateTimeOffset.UtcNow.ToString("O"))).ExecuteNonQuery();
        Command(c, "INSERT INTO sessions (token_hash, user_id, expires_utc, created_utc) VALUES (@hash, @id, @expires, @created)",
            ("@hash", TokenHash(token)), ("@id", user.ToString()), ("@expires", expires.ToString("O")), ("@created", DateTimeOffset.UtcNow.ToString("O"))).ExecuteNonQuery();
        return (token, expires);
    }

    public Session? FindSession(string token) {
        using var c = Open();
        using var reader = Command(c, "SELECT user_id, expires_utc FROM sessions WHERE token_hash = @hash", ("@hash", TokenHash(token))).ExecuteReader();
        if (!reader.Read())
            return null;
        var session = new Session(Guid.Parse(reader.GetString(0)), DateTimeOffset.Parse(reader.GetString(1), null, System.Globalization.DateTimeStyles.RoundtripKind));
        return session.Expires > DateTimeOffset.UtcNow ? session : null;
    }

    public void DeleteSession(string token) {
        using var c = Open();
        Command(c, "DELETE FROM sessions WHERE token_hash = @hash", ("@hash", TokenHash(token))).ExecuteNonQuery();
    }

    private static string TokenHash(string token) => Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(token)));
}

// ---------------------------------------------------------------------------------------------

static class Cli {
    public static string? Value(string[] args, string name) {
        var i = Array.IndexOf(args, name);
        return i >= 0 && i + 1 < args.Length ? args[i + 1] : null;
    }

    /// <summary>True when this token is the value of a --flag that takes one.</summary>
    public static bool IsValueOf(string[] args, string token) {
        var i = Array.IndexOf(args, token);
        return i > 0 && args[i - 1] is "--config" or "--password" or "--email";
    }
}

static class Admin {
    public static int Run(string command, string[] args, AccountStore store) {
        var positional = args.Where(a => !a.StartsWith("--") && !Cli.IsValueOf(args, a)).Skip(1).ToArray();
        switch (command) {
            case "add": {
                if (positional.Length < 1) return Usage();
                var name = positional[0];
                if (!Accounts.ValidUsername(name, out var why)) return Fail(why);
                if (store.FindByName(name) is not null) return Fail($"{name} already exists.");
                var password = Cli.Value(args, "--password") ?? Passwords.Generate();
                if (password.Length < Accounts.MinPasswordLength) return Fail($"Password must be at least {Accounts.MinPasswordLength} characters.");
                var account = store.Create(name, Passwords.Hash(password), Cli.Value(args, "--email"));
                Console.WriteLine($"created {account.Username}  id {account.UserId}");
                Console.WriteLine($"password: {password}");
                return 0;
            }
            case "passwd": {
                if (positional.Length < 1) return Usage();
                var account = store.FindByName(positional[0]);
                if (account is null) return Fail($"No account named {positional[0]}.");
                var password = Cli.Value(args, "--password") ?? Passwords.Generate();
                if (password.Length < Accounts.MinPasswordLength) return Fail($"Password must be at least {Accounts.MinPasswordLength} characters.");
                store.SetPassword(account.UserId, Passwords.Hash(password));
                Console.WriteLine($"password for {account.Username} replaced; every login token dropped");
                Console.WriteLine($"password: {password}");
                return 0;
            }
            case "lock":
            case "unlock": {
                if (positional.Length < 1) return Usage();
                var account = store.FindByName(positional[0]);
                if (account is null) return Fail($"No account named {positional[0]}.");
                store.SetLocked(account.UserId, command == "lock");
                Console.WriteLine($"{account.Username} {(command == "lock" ? "locked; every login token dropped" : "unlocked")}");
                return 0;
            }
            case "show": {
                if (positional.Length < 1) return Usage();
                var account = store.FindByName(positional[0]);
                if (account is null) return Fail($"No account named {positional[0]}.");
                Print(account);
                return 0;
            }
            case "list": {
                var all = store.List();
                foreach (var account in all)
                    Print(account);
                Console.WriteLine($"{all.Count} account(s)");
                return 0;
            }
            default:
                return Usage();
        }
    }

    private static void Print(Account a) =>
        Console.WriteLine($"{a.Username,-32} {a.UserId} created {a.Created:yyyy-MM-dd}{(a.Locked ? "  LOCKED" : "")}{(a.Email is null ? "" : "  " + a.Email)}");

    private static int Fail(string message) {
        Console.Error.WriteLine(message);
        return 1;
    }

    private static int Usage() {
        Console.Error.WriteLine("usage: FS13.Auth [--config <authconfig.txt>] serve");
        Console.Error.WriteLine("       FS13.Auth add <username> [--password <pw>] [--email <address>]");
        Console.Error.WriteLine("       FS13.Auth passwd <username> [--password <pw>]");
        Console.Error.WriteLine("       FS13.Auth lock|unlock|show <username>");
        Console.Error.WriteLine("       FS13.Auth list");
        return 2;
    }
}
