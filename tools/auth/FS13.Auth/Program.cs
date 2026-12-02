// FS13 account service: the server side of Robust Toolbox's authentication protocol, so an
// OpenDream (or any Robust) server whose auth.server points here verifies players against
// this database. One process, one file. The accounts live in SQLite or in the game's own
// MariaDB (the one config/dbconfig.txt names, tables auth_accounts, auth_sessions and auth_ss14_claims).
//
// With UPSTREAM_SS14 on, players with Space Station 14 accounts keep joining through the
// SS14 launcher: a join the service does not know is looked up on Space Station 14's auth
// server, exactly the question the game server would have asked it directly. Both kinds of
// account on one server, one auth.server setting, and a name (a ckey, to the game) can only
// belong to one of them: NAME_CLASH says which. ss14, the default: a Space Station 14 account
// keeps a name an FS13 account also has, and that FS13 account is refused at sign-in and at
// the door. fs13: the FS13 account keeps it and the SS14 player is refused.
//
// The HTTP contract is the one the Space Station 14 launcher and the engine already speak:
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
// Run:    FS13.Auth serve [--config <path>]                     (scripts/opendream/auth-server.ps1 does this)
// Admin:  FS13.Auth add|passwd|lock|unlock|list|show|import-players ...  (scripts/opendream/auth-admin.ps1)
// Backup: FS13.Auth backup [file] | restore <file> --yes         (scripts/db_backup runs the first with every database backup)

using System.Collections.Concurrent;
using System.Data.Common;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Data.Sqlite;
using MySqlConnector;

var configPath = Cli.Value(args, "--config") ?? AuthConfig.FindDefaultPath();
AuthConfig config;
AccountStore store;
try {
    config = AuthConfig.Load(configPath);
    store = new AccountStore(config);
    store.EnsureSchema();
} catch (Exception e) {
    Console.Error.WriteLine($"FS13.Auth cannot start: {e.Message}");
    return 1;
}

var command = args.FirstOrDefault(a => !a.StartsWith("--") && !Cli.IsValueOf(args, a)) ?? "serve";
if (command != "serve") {
    try {
        return Admin.Run(command, args, store, config);
    } catch (Exception e) {
        Console.Error.WriteLine($"FAILED: {e.Message}");
        return 1;
    }
}

var builder = WebApplication.CreateBuilder(new WebApplicationOptions { Args = Array.Empty<string>() });
builder.WebHost.UseUrls(config.Listen);
builder.Logging.ClearProviders();
builder.Logging.AddSimpleConsole(o => { o.SingleLine = true; o.TimestampFormat = "yyyy-MM-dd HH:mm:ss "; });
builder.Logging.AddFilter("Microsoft", LogLevel.Warning);

var app = builder.Build();
var log = app.Logger;
var joins = new PendingJoins();
var limiter = new RateLimiter(config.RateLimit, TimeSpan.FromMinutes(10));
var upstream = new Upstream(config, log, store);

app.MapGet("/", () => Results.Text("FS13 account service"));

// ---- launcher-facing: accounts and tokens ----

app.MapPost("/api/auth/authenticate", async (AuthenticateRequest req, HttpContext ctx) => {
    var ip = ClientIp(ctx);
    if (!limiter.Allowed(ip))
        return Results.StatusCode(StatusCodes.Status429TooManyRequests);
    if ((req.Username is null) == (req.UserId is null) || string.IsNullOrEmpty(req.Password))
        return Results.BadRequest();

    var account = req.Username is not null ? store.FindByName(req.Username) : store.FindById(req.UserId!.Value);
    if (account is null || !Passwords.Verify(req.Password, account.PasswordHash)) {
        limiter.Failed(ip);
        log.LogInformation("Sign-in refused for {Name} from {Ip}", req.Username ?? req.UserId!.ToString(), ip);
        var hint = upstream.Enabled && account is null
            ? "Invalid login credentials. A Space Station 14 account signs in through the SS14 launcher or FS13.Login --ss14."
            : "Invalid login credentials.";
        return Results.Json(new AuthenticateDenyResponse([hint], "InvalidCredentials"), statusCode: 401);
    }
    if (account.Locked) {
        log.LogInformation("Sign-in refused for locked account {Name} from {Ip}", account.Username, ip);
        return Results.Json(new AuthenticateDenyResponse(["Account locked by administrator."], "AccountLocked"), statusCode: 401);
    }
    if (await upstream.OwnsName(account.Username)) {
        log.LogInformation("Sign-in refused for {Name} from {Ip}: a Space Station 14 account has that name (NAME_CLASH ss14)", account.Username, ip);
        return Results.Json(new AuthenticateDenyResponse([
            "A Space Station 14 account has this name, and on this server it keeps it. Ask an administrator for an FS13 account under another name."],
            "AccountLocked"), statusCode: 401);
    }

    var (token, expires) = store.CreateSession(account.UserId, config.TokenLifetime);
    log.LogInformation("{Name} signed in from {Ip}", account.Username, ip);
    return Results.Json(new AuthenticateResponse(token, account.Username, account.UserId, expires));
});

app.MapPost("/api/auth/register", async (RegisterRequest req, HttpContext ctx) => {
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
    if (problems.Count == 0 && store.FindByCkey(req.Username!) is not null)
        problems.Add("That username is taken.");
    if (problems.Count == 0 && upstream.Enabled) {
        // One name, one owner: a name that exists on Space Station 14 would let its holder and this
        // registrant share a ckey, i.e. each other's characters.
        var taken = await upstream.NameExists(req.Username!);
        if (taken is null)
            problems.Add("Could not check the name against Space Station 14's accounts right now; try again in a minute.");
        else if (taken == true)
            problems.Add("That name belongs to a Space Station 14 account. Sign in with it (SS14 launcher or FS13.Login --ss14), or pick another name.");
    }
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

app.MapGet("/api/session/hasJoined", async (string? hash, Guid? userId) => {
    if (userId is null || !Base64.TryDecode(hash, out var hashBytes) || hashBytes.Length != 32)
        return Results.BadRequest();

    var account = store.FindById(userId.Value);
    if (account is not null) {
        if (account.Locked || !joins.Take(userId.Value, hashBytes)) {
            log.LogInformation("hasJoined: no pending join for {Name}", account.Username);
            return Results.Json(new HasJoinedResponse(false, null, null));
        }
        if (await upstream.OwnsName(account.Username)) {
            log.LogWarning("Refused FS13 account {Name}: a Space Station 14 account has that name (NAME_CLASH ss14)", account.Username);
            return Results.Json(new HasJoinedResponse(false, null, null));
        }
        log.LogInformation("{Name} joined a server", account.Username);
        return Results.Json(new HasJoinedResponse(true, account.ToQueryResponse(), new HasJoinedConnectionData([], 0.5f)));
    }

    if (!upstream.Enabled) {
        log.LogInformation("hasJoined: unknown user {Id}", userId);
        return Results.Json(new HasJoinedResponse(false, null, null));
    }

    // Not one of ours: a Space Station 14 account joining through the launcher. Ask SS14's auth server
    // the same question the game server would have asked it directly, and pass its answer through.
    var answer = await upstream.HasJoined(hash!, userId.Value);
    if (answer is null)
        return Results.Json(new HasJoinedResponse(false, null, null));
    // One ckey, one owner: the game keys players by the name lowercased without underscores, so an FS13
    // account with this player's ckey would share characters with it. NAME_CLASH ss14 lets this player in
    // and refuses that FS13 account from then on; fs13 refuses this player.
    if (answer is { IsValid: true, UserData: not null } && store.FindByCkey(answer.UserData.UserName) is { } clash) {
        if (!config.Ss14WinsNameClash) {
            log.LogWarning("Refused Space Station 14 account {Name}: the FS13 account {Fs13} has its ckey (NAME_CLASH fs13)", answer.UserData.UserName, clash.Username);
            return Results.Json(new HasJoinedResponse(false, null, null));
        }
        upstream.Owns(clash.Username, answer.UserData.UserName);
        log.LogWarning("Space Station 14 account {Name} has the ckey of the FS13 account {Fs13}: the SS14 player joins, the FS13 account is refused (NAME_CLASH ss14)",
            answer.UserData.UserName, clash.Username);
    }
    if (answer.IsValid)
        log.LogInformation("{Name} joined a server with a Space Station 14 account", answer.UserData?.UserName ?? userId.ToString());
    return Results.Json(answer);
});

// ---- lookups (bans, admin tools): ours first, then Space Station 14's ----

app.MapGet("/api/query/name", async (string? name) => {
    if (string.IsNullOrEmpty(name))
        return Results.NotFound();
    var account = store.FindByName(name);
    if (account is not null && !await upstream.OwnsName(account.Username))
        return Results.Json(account.ToQueryResponse());
    var remote = upstream.Enabled ? await upstream.QueryName(name) : null;
    if (remote is null && account is not null)
        return Results.Json(account.ToQueryResponse());
    return remote is null ? Results.NotFound() : Results.Json(remote);
});

app.MapGet("/api/query/userid", async (Guid? userId) => {
    if (userId is null)
        return Results.NotFound();
    var account = store.FindById(userId.Value);
    if (account is not null)
        return Results.Json(account.ToQueryResponse());
    var remote = upstream.Enabled ? await upstream.QueryUserId(userId.Value) : null;
    return remote is null ? Results.NotFound() : Results.Json(remote);
});

log.LogInformation("FS13 account service listening on {Listen}; public address {Public}; store {Store}; registration {Reg}; Space Station 14 accounts {Ss14}; {Count} accounts",
    config.Listen, config.PublicUrl, config.StoreDescription, config.RegistrationOpen ? "open" : "closed",
    config.UpstreamSs14 ? $"accepted via {config.UpstreamSs14Url}, NAME_CLASH {(config.Ss14WinsNameClash ? "ss14" : "fs13")}" : "not accepted", store.Count());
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

    /// <summary>The game's key for a player: the name lowercased, everything but a-z, 0-9 and @ dropped (OpenDream's ckey()).</summary>
    public static string Ckey(string name) =>
        new(name.ToLowerInvariant().Where(c => c is >= 'a' and <= 'z' or >= '0' and <= '9' or '@').ToArray());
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

/// <summary>Space Station 14's auth server, asked about accounts that are not ours.</summary>
sealed class Upstream(AuthConfig cfg, ILogger log, AccountStore store) {
    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);
    private readonly HttpClient _http = new() { Timeout = TimeSpan.FromSeconds(10) };

    public bool Enabled => cfg.UpstreamSs14;

    private readonly ConcurrentDictionary<string, (bool Exists, DateTime When)> _names = new();

    /// <summary>
    /// NAME_CLASH ss14: true when a Space Station 14 account has this FS13 account's name, or an SS14 player
    /// with its ckey has joined (a claim kept in the store, so it outlasts a restart), so the FS13 account is
    /// refused. SS14's answer about the name is kept for an hour. When SS14 cannot be asked and nothing is
    /// known, false: an outage does not lock FS13 players out.
    /// </summary>
    public async Task<bool> OwnsName(string name) {
        if (!Enabled || !cfg.Ss14WinsNameClash)
            return false;
        var key = name.ToLowerInvariant();
        if (store.HasSs14Claim(name))
            return true;
        if (_names.TryGetValue(key, out var known) && DateTime.UtcNow - known.When < TimeSpan.FromHours(1))
            return known.Exists;
        var exists = await NameExists(name);
        if (exists is null)
            return _names.TryGetValue(key, out known) && known.Exists;
        _names[key] = (exists.Value, DateTime.UtcNow);
        return exists.Value;
    }

    /// <summary>An SS14 player joined with this FS13 account's ckey: the FS13 account is refused from now on.</summary>
    public void Owns(string fs13Name, string ss14Name) => store.RecordSs14Claim(fs13Name, ss14Name);

    public async Task<HasJoinedResponse?> HasJoined(string hashUrl, Guid userId) {
        try {
            using var response = await _http.GetAsync($"{cfg.UpstreamSs14Url}api/session/hasJoined?hash={Uri.EscapeDataString(hashUrl)}&userId={userId}");
            if (!response.IsSuccessStatusCode) {
                log.LogWarning("Space Station 14 auth answered {Status} to hasJoined", (int)response.StatusCode);
                return null;
            }
            return await response.Content.ReadFromJsonAsync<HasJoinedResponse>(Json);
        } catch (Exception e) {
            log.LogWarning("Space Station 14 auth unreachable for hasJoined: {Error}", e.Message);
            return null;
        }
    }

    /// <summary>true/false when SS14 answered, null when it could not be asked.</summary>
    public async Task<bool?> NameExists(string name) {
        try {
            using var response = await _http.GetAsync($"{cfg.UpstreamSs14Url}api/query/name?name={Uri.EscapeDataString(name)}");
            if (response.IsSuccessStatusCode) return true;
            if (response.StatusCode == System.Net.HttpStatusCode.NotFound) return false;
            return null;
        } catch (Exception e) {
            log.LogWarning("Space Station 14 auth unreachable for a name check: {Error}", e.Message);
            return null;
        }
    }

    public Task<QueryUserResponse?> QueryName(string name) => Query($"api/query/name?name={Uri.EscapeDataString(name)}");
    public Task<QueryUserResponse?> QueryUserId(Guid userId) => Query($"api/query/userid?userId={userId}");

    private async Task<QueryUserResponse?> Query(string path) {
        try {
            using var response = await _http.GetAsync(cfg.UpstreamSs14Url + path);
            return response.IsSuccessStatusCode ? await response.Content.ReadFromJsonAsync<QueryUserResponse>(Json) : null;
        } catch (Exception) {
            return null;
        }
    }
}

// ---------------------------------------------------------------------------------------------

sealed class AuthConfig {
    public string Listen { get; private set; } = "http://0.0.0.0:5580";
    public string PublicUrl { get; private set; } = "http://127.0.0.1:5580/";
    public string Store { get; private set; } = "sqlite";
    public string SqlitePath { get; private set; } = "data/auth/accounts.db";
    public string DbAddress { get; private set; } = "127.0.0.1";
    public int DbPort { get; private set; } = 3306;
    public string DbDatabase { get; private set; } = "";
    public string DbLogin { get; private set; } = "";
    public string DbPassword { get; private set; } = "";
    public bool DbFromGameConfig { get; private set; }
    public bool RegistrationOpen { get; private set; } = true;
    public bool UpstreamSs14 { get; private set; } = true;
    public string UpstreamSs14Url { get; private set; } = "https://auth.spacestation14.com/";
    public bool Ss14WinsNameClash { get; private set; } = true;
    public TimeSpan TokenLifetime { get; private set; } = TimeSpan.FromDays(30);
    public int RateLimit { get; private set; } = 20;
    public string RootDir { get; private set; } = Directory.GetCurrentDirectory();

    public string StoreDescription => Store == "mariadb"
        ? $"mariadb {DbLogin}@{DbAddress}:{DbPort}/{DbDatabase}{(DbFromGameConfig ? " (the game's own database, from config/dbconfig.txt)" : "")}"
        : $"sqlite {SqlitePath}";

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
        var dbGiven = false;
        foreach (var (key, value) in KeyValueLines(full)) {
            switch (key.ToUpperInvariant()) {
                case "LISTEN": cfg.Listen = value; break;
                case "PUBLIC_URL": cfg.PublicUrl = WithSlash(value); break;
                case "STORE": {
                    var parts = value.Split([' ', '\t'], 2, StringSplitOptions.RemoveEmptyEntries);
                    cfg.Store = parts[0].ToLowerInvariant();
                    if (cfg.Store == "sqlite" && parts.Length > 1)
                        cfg.SqlitePath = parts[1].Trim();
                    break;
                }
                case "DB_ADDRESS": cfg.DbAddress = value; dbGiven = true; break;
                case "DB_PORT": cfg.DbPort = int.Parse(value); dbGiven = true; break;
                case "DB_DATABASE": cfg.DbDatabase = value; dbGiven = true; break;
                case "DB_LOGIN": cfg.DbLogin = value; dbGiven = true; break;
                case "DB_PASSWORD": cfg.DbPassword = value; dbGiven = true; break;
                case "DB_CONFIG": {
                    // A dbconfig.txt-style file (ADDRESS, PORT, DATABASE, LOGIN, PASSWORD) that git never
                    // tracks, so this file can stay in the repository without a password in it.
                    var file = Path.IsPathRooted(value) ? value : Path.Combine(cfg.RootDir, value);
                    (cfg.DbAddress, cfg.DbPort, cfg.DbDatabase, cfg.DbLogin, cfg.DbPassword) = ReadDbConfig(file);
                    dbGiven = true;
                    break;
                }
                case "REGISTRATION": cfg.RegistrationOpen = value.Equals("open", StringComparison.OrdinalIgnoreCase); break;
                case "UPSTREAM_SS14": cfg.UpstreamSs14 = IsOn(value); break;
                case "UPSTREAM_SS14_URL": cfg.UpstreamSs14Url = WithSlash(value); break;
                case "NAME_CLASH": cfg.Ss14WinsNameClash = value.ToLowerInvariant() switch {
                    "ss14" => true,
                    "fs13" => false,
                    _ => throw new InvalidOperationException($"authconfig: NAME_CLASH must be 'ss14' or 'fs13', not '{value}'"),
                }; break;
                case "TOKEN_DAYS": cfg.TokenLifetime = TimeSpan.FromDays(double.Parse(value)); break;
                case "RATE_LIMIT": cfg.RateLimit = int.Parse(value); break;
                default: Console.Error.WriteLine($"authconfig: unknown key {key} ignored"); break;
            }
        }
        if (cfg.Store is not ("sqlite" or "mariadb"))
            throw new InvalidOperationException($"authconfig: STORE must be 'sqlite <file>' or 'mariadb', not '{cfg.Store}'");
        if (cfg.Store == "mariadb" && !dbGiven) {
            // No DB_* lines: the accounts go into the game's own database, the one the server itself uses.
            var game = cfg.LoadGameDb();
            (cfg.DbAddress, cfg.DbPort, cfg.DbDatabase, cfg.DbLogin, cfg.DbPassword) = game;
            cfg.DbFromGameConfig = true;
        }
        return cfg;
    }

    /// <summary>The game's database from config/dbconfig.txt (ADDRESS, PORT, DATABASE, LOGIN, PASSWORD).</summary>
    public (string Address, int Port, string Database, string Login, string Password) LoadGameDb() {
        var path = Path.Combine(RootDir, "config", "dbconfig.txt");
        if (!File.Exists(path))
            throw new InvalidOperationException($"{path} not found: STORE mariadb without DB_* lines uses the game's database, so config/dbconfig.txt must exist.");
        return ReadDbConfig(path);
    }

    /// <summary>Any file in dbconfig.txt's format.</summary>
    private static (string Address, int Port, string Database, string Login, string Password) ReadDbConfig(string path) {
        if (!File.Exists(path))
            throw new InvalidOperationException($"{path} not found.");
        string address = "127.0.0.1", database = "", login = "", password = "";
        var port = 3306;
        foreach (var (key, value) in KeyValueLines(path)) {
            switch (key.ToUpperInvariant()) {
                case "ADDRESS": address = value; break;
                case "PORT": port = int.Parse(value); break;
                case "DATABASE": database = value; break;
                case "LOGIN": login = value; break;
                case "PASSWORD": password = value; break;
            }
        }
        if (database.Length == 0 || login.Length == 0)
            throw new InvalidOperationException($"{path} has no DATABASE/LOGIN lines.");
        return (address, port, database, login, password);
    }

    /// <summary>"KEY value" lines, # comments, the format of every file in config/.</summary>
    private static IEnumerable<(string Key, string Value)> KeyValueLines(string path) {
        foreach (var raw in File.ReadAllLines(path, Encoding.UTF8)) {
            var line = raw.Trim().TrimStart('﻿');
            if (line.Length == 0 || line[0] == '#')
                continue;
            var split = line.IndexOfAny([' ', '\t']);
            yield return split < 0 ? (line, "") : (line[..split], line[(split + 1)..].Trim());
        }
    }

    private static string WithSlash(string url) => url.EndsWith('/') ? url : url + "/";
    private static bool IsOn(string value) => value.ToLowerInvariant() is "on" or "true" or "yes" or "1";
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

    /// <summary>The tables of the store, in the order a backup file lists them.</summary>
    public static readonly string[] Tables = ["auth_accounts", "auth_sessions", "auth_ss14_claims"];

    /// <summary>Every row of every table, read in one transaction so the copy is of one moment.</summary>
    public Dictionary<string, List<Dictionary<string, object?>>> Export() {
        using var c = Open();
        using var transaction = c.BeginTransaction();
        var tables = new Dictionary<string, List<Dictionary<string, object?>>>();
        foreach (var table in Tables) {
            var rows = new List<Dictionary<string, object?>>();
            using var command = Command(c, $"SELECT * FROM {table}");
            command.Transaction = transaction;
            using var reader = command.ExecuteReader();
            while (reader.Read()) {
                var row = new Dictionary<string, object?>(reader.FieldCount);
                for (var i = 0; i < reader.FieldCount; i++)
                    row[reader.GetName(i)] = reader.IsDBNull(i) ? null : reader.GetValue(i);
                rows.Add(row);
            }

            tables[table] = rows;
        }

        transaction.Commit();
        return tables;
    }

    /// <summary>
    /// Replaces every row of every table with the given ones, in one transaction: all of it or none. Only the
    /// columns a table has are written, so a file from an older or newer version still loads.
    /// </summary>
    public void Import(Dictionary<string, List<Dictionary<string, object?>>> tables) {
        using var c = Open();
        using var transaction = c.BeginTransaction();
        foreach (var table in Tables) {
            var columns = new List<string>();
            using (var probe = Command(c, $"SELECT * FROM {table} WHERE 1 = 0")) {
                probe.Transaction = transaction;
                using var reader = probe.ExecuteReader();
                for (var i = 0; i < reader.FieldCount; i++)
                    columns.Add(reader.GetName(i));
            }

            using (var clear = Command(c, $"DELETE FROM {table}")) {
                clear.Transaction = transaction;
                clear.ExecuteNonQuery();
            }

            if (!tables.TryGetValue(table, out var rows))
                continue;

            foreach (var row in rows) {
                var named = row.ToDictionary(pair => pair.Key, pair => pair.Value, StringComparer.OrdinalIgnoreCase);
                var used = columns.Where(named.ContainsKey).ToArray();
                if (used.Length == 0)
                    continue;

                var sql = $"INSERT INTO {table} ({string.Join(", ", used)}) VALUES ({string.Join(", ", used.Select((_, i) => "@v" + i))})";
                using var insert = Command(c, sql, used.Select((column, i) => ("@v" + i, named[column])).ToArray());
                insert.Transaction = transaction;
                insert.ExecuteNonQuery();
            }
        }

        transaction.Commit();
    }

    public void EnsureSchema() {
        using var c = Open();
        foreach (var sql in new[] {
            "CREATE TABLE IF NOT EXISTS auth_accounts (user_id CHAR(36) NOT NULL PRIMARY KEY, username VARCHAR(32) NOT NULL, username_lower VARCHAR(32) NOT NULL UNIQUE, password_hash VARCHAR(255) NOT NULL, created_utc VARCHAR(40) NOT NULL, locked INT NOT NULL DEFAULT 0, email VARCHAR(255) NULL)",
            "CREATE TABLE IF NOT EXISTS auth_sessions (token_hash CHAR(64) NOT NULL PRIMARY KEY, user_id CHAR(36) NOT NULL, expires_utc VARCHAR(40) NOT NULL, created_utc VARCHAR(40) NOT NULL)",
            "CREATE INDEX IF NOT EXISTS auth_sessions_user ON auth_sessions (user_id)",
            "CREATE TABLE IF NOT EXISTS auth_ss14_claims (username_lower VARCHAR(32) NOT NULL PRIMARY KEY, ss14_name VARCHAR(32) NOT NULL, claimed_utc VARCHAR(40) NOT NULL)",
        })
            Command(c, sql).ExecuteNonQuery();
    }

    public int Count() {
        using var c = Open();
        return Convert.ToInt32(Command(c, "SELECT COUNT(*) FROM auth_accounts").ExecuteScalar());
    }

    public Account? FindByName(string name) => FindWhere("username_lower = @v", name.ToLowerInvariant());
    public Account? FindByCkey(string name) => FindWhere("REPLACE(username_lower, '_', '') = @v", Accounts.Ckey(name));
    public Account? FindById(Guid id) => FindWhere("user_id = @v", id.ToString());

    /// <summary>NAME_CLASH ss14: an SS14 player joined with this FS13 account's ckey, so the account stays refused.</summary>
    public void RecordSs14Claim(string fs13Name, string ss14Name) {
        using var c = Open();
        Command(c, "REPLACE INTO auth_ss14_claims (username_lower, ss14_name, claimed_utc) VALUES (@lower, @ss14, @at)",
            ("@lower", fs13Name.ToLowerInvariant()), ("@ss14", ss14Name), ("@at", DateTimeOffset.UtcNow.ToString("O"))).ExecuteNonQuery();
    }

    public bool HasSs14Claim(string fs13Name) {
        using var c = Open();
        return Convert.ToInt64(Command(c, "SELECT COUNT(*) FROM auth_ss14_claims WHERE username_lower = @lower",
            ("@lower", fs13Name.ToLowerInvariant())).ExecuteScalar()) > 0;
    }

    private Account? FindWhere(string where, string value) {
        using var c = Open();
        using var reader = Command(c, $"SELECT user_id, username, password_hash, created_utc, locked, email FROM auth_accounts WHERE {where}", ("@v", value)).ExecuteReader();
        return reader.Read() ? Read(reader) : null;
    }

    private static Account Read(DbDataReader r) => new(
        Guid.Parse(r.GetString(0)), r.GetString(1), r.GetString(2),
        DateTimeOffset.Parse(r.GetString(3), null, System.Globalization.DateTimeStyles.RoundtripKind),
        Convert.ToInt32(r.GetValue(4)) != 0, r.IsDBNull(5) ? null : r.GetString(5));

    public List<Account> List() {
        using var c = Open();
        using var reader = Command(c, "SELECT user_id, username, password_hash, created_utc, locked, email FROM auth_accounts ORDER BY username_lower").ExecuteReader();
        var list = new List<Account>();
        while (reader.Read())
            list.Add(Read(reader));
        return list;
    }

    public Account Create(string username, string passwordHash, string? email) {
        var account = new Account(Guid.NewGuid(), username, passwordHash, DateTimeOffset.UtcNow, false, string.IsNullOrWhiteSpace(email) ? null : email.Trim());
        using var c = Open();
        Command(c, "INSERT INTO auth_accounts (user_id, username, username_lower, password_hash, created_utc, locked, email) VALUES (@id, @name, @lower, @hash, @created, 0, @email)",
            ("@id", account.UserId.ToString()), ("@name", username), ("@lower", username.ToLowerInvariant()), ("@hash", passwordHash),
            ("@created", account.Created.ToString("O")), ("@email", account.Email)).ExecuteNonQuery();
        return account;
    }

    public void SetPassword(Guid user, string passwordHash) {
        using var c = Open();
        Command(c, "UPDATE auth_accounts SET password_hash = @hash WHERE user_id = @id", ("@hash", passwordHash), ("@id", user.ToString())).ExecuteNonQuery();
        Command(c, "DELETE FROM auth_sessions WHERE user_id = @id", ("@id", user.ToString())).ExecuteNonQuery();
    }

    public void SetLocked(Guid user, bool locked) {
        using var c = Open();
        Command(c, "UPDATE auth_accounts SET locked = @locked WHERE user_id = @id", ("@locked", locked ? 1 : 0), ("@id", user.ToString())).ExecuteNonQuery();
        if (locked)
            Command(c, "DELETE FROM auth_sessions WHERE user_id = @id", ("@id", user.ToString())).ExecuteNonQuery();
    }

    /// <summary>A fresh login token for the account; only its SHA-256 is stored.</summary>
    public (string Token, DateTimeOffset Expires) CreateSession(Guid user, TimeSpan lifetime) {
        var token = Base64.UrlEncode(RandomNumberGenerator.GetBytes(32));
        var expires = DateTimeOffset.UtcNow + lifetime;
        using var c = Open();
        Command(c, "DELETE FROM auth_sessions WHERE expires_utc < @now", ("@now", DateTimeOffset.UtcNow.ToString("O"))).ExecuteNonQuery();
        Command(c, "INSERT INTO auth_sessions (token_hash, user_id, expires_utc, created_utc) VALUES (@hash, @id, @expires, @created)",
            ("@hash", TokenHash(token)), ("@id", user.ToString()), ("@expires", expires.ToString("O")), ("@created", DateTimeOffset.UtcNow.ToString("O"))).ExecuteNonQuery();
        return (token, expires);
    }

    public Session? FindSession(string token) {
        using var c = Open();
        using var reader = Command(c, "SELECT user_id, expires_utc FROM auth_sessions WHERE token_hash = @hash", ("@hash", TokenHash(token))).ExecuteReader();
        if (!reader.Read())
            return null;
        var session = new Session(Guid.Parse(reader.GetString(0)), DateTimeOffset.Parse(reader.GetString(1), null, System.Globalization.DateTimeStyles.RoundtripKind));
        return session.Expires > DateTimeOffset.UtcNow ? session : null;
    }

    public void DeleteSession(string token) {
        using var c = Open();
        Command(c, "DELETE FROM auth_sessions WHERE token_hash = @hash", ("@hash", TokenHash(token))).ExecuteNonQuery();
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
        return i > 0 && args[i - 1] is "--config" or "--password" or "--email" or "--reason" or "--minutes";
    }
}

/// <summary>
/// A backup of the account store as one JSON file: the same file whether the accounts live in SQLite or in
/// MariaDB, so it also moves them from one to the other. It holds password hashes and sign-in token hashes
/// (never a password or a token): keep it where git does not track it (backups/ is ignored).
/// </summary>
static class AccountBackup {
    private const string Format = "fs13-accounts-backup";

    /// <summary>Writes the whole store to the file (first to a .tmp beside it, so a half-written file never has the real name).</summary>
    public static string Write(AccountStore store, AuthConfig cfg, string file) {
        var tables = store.Export();
        var document = new Dictionary<string, object?> {
            ["format"] = Format,
            ["version"] = 1,
            ["created_utc"] = DateTime.UtcNow.ToString("o"),
            ["store"] = cfg.StoreDescription,
            ["tables"] = tables,
        };

        Directory.CreateDirectory(Path.GetDirectoryName(file)!);
        var temporary = file + ".tmp";
        File.WriteAllText(temporary, JsonSerializer.Serialize(document, new JsonSerializerOptions { WriteIndented = true }), new UTF8Encoding(false));
        File.Move(temporary, file, overwrite: true);
        return Describe(tables);
    }

    public static Dictionary<string, List<Dictionary<string, object?>>> Read(string file) {
        if (!File.Exists(file))
            throw new InvalidOperationException($"no such file: {file}");

        JsonDocument document;
        try {
            document = JsonDocument.Parse(File.ReadAllText(file, Encoding.UTF8));
        } catch (JsonException) {
            throw new InvalidOperationException($"{file} is not an account backup made by 'FS13.Auth backup'");
        }

        using var parsed = document;
        var root = document.RootElement;
        if (root.ValueKind != JsonValueKind.Object || !root.TryGetProperty("format", out var format) || format.GetString() != Format ||
            !root.TryGetProperty("tables", out var tablesElement) || tablesElement.ValueKind != JsonValueKind.Object)
            throw new InvalidOperationException($"{file} is not an account backup made by 'FS13.Auth backup'");

        var tables = new Dictionary<string, List<Dictionary<string, object?>>>();
        foreach (var table in AccountStore.Tables) {
            var rows = new List<Dictionary<string, object?>>();
            if (tablesElement.TryGetProperty(table, out var rowsElement) && rowsElement.ValueKind == JsonValueKind.Array) {
                foreach (var rowElement in rowsElement.EnumerateArray()) {
                    var row = new Dictionary<string, object?>();
                    foreach (var column in rowElement.EnumerateObject())
                        row[column.Name] = Value(column.Value);
                    rows.Add(row);
                }
            }

            tables[table] = rows;
        }

        if (tables["auth_accounts"].Count == 0)
            throw new InvalidOperationException($"{file} holds no accounts; refusing to empty the store with it");
        return tables;
    }

    public static string Describe(Dictionary<string, List<Dictionary<string, object?>>> tables) =>
        $"{tables["auth_accounts"].Count} accounts, {tables["auth_sessions"].Count} sign-ins, {tables["auth_ss14_claims"].Count} name claims";

    private static object? Value(JsonElement element) => element.ValueKind switch {
        JsonValueKind.Null or JsonValueKind.Undefined => null,
        JsonValueKind.String => element.GetString(),
        JsonValueKind.True => 1L,
        JsonValueKind.False => 0L,
        JsonValueKind.Number => element.TryGetInt64(out var whole) ? whole : element.GetDouble(),
        _ => element.GetRawText(),
    };
}

static class Admin {
    public static int Run(string command, string[] args, AccountStore store, AuthConfig cfg) {
        var positional = args.Where(a => !a.StartsWith("--") && !Cli.IsValueOf(args, a)).Skip(1).ToArray();
        switch (command) {
            case "add": {
                if (positional.Length < 1) return Usage();
                var name = positional[0];
                if (!Accounts.ValidUsername(name, out var why)) return Fail(why);
                if (store.FindByCkey(name) is { } same) return Fail($"{name} already exists as {same.Username} (one ckey, one account).");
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
            case "import-players":
                return ImportPlayers(store, cfg, dryRun: args.Contains("--dry-run"));
            case "backup": {
                var file = positional.Length >= 1
                    ? Path.GetFullPath(positional[0])
                    : Path.Combine(cfg.RootDir, "backups", $"accounts_{DateTime.Now:yyyy-MM-dd_HH-mm-ss}.json");
                var counts = AccountBackup.Write(store, cfg, file);
                Console.WriteLine($"accounts backup: {file} ({counts})");
                return 0;
            }
            case "restore": {
                if (positional.Length < 1) return Usage();
                var file = Path.GetFullPath(positional[0]);
                var tables = AccountBackup.Read(file);
                var inFile = AccountBackup.Describe(tables);
                if (!args.Contains("--yes"))
                    return Fail($"{file} holds {inFile}.\nRestoring REPLACES every account, sign-in and name claim in {cfg.StoreDescription} with them.\nRun it again with --yes to do it; what is in the store now is saved to backups first.");

                var before = Path.Combine(cfg.RootDir, "backups", $"accounts_before-restore_{DateTime.Now:yyyy-MM-dd_HH-mm-ss}.json");
                Console.WriteLine($"saved the store as it was: {before} ({AccountBackup.Write(store, cfg, before)})");
                store.Import(tables);
                Console.WriteLine($"restored {inFile} from {file} into {cfg.StoreDescription}");
                return 0;
            }
            case "bans":
                return Bans.Run(positional, args, cfg);
            default:
                return Usage();
        }
    }

    /// <summary>
    /// One account per ckey the game has ever seen (ss13_player in the game's database), each with a
    /// generated password printed once, so existing BYOND players keep their characters, money and ships
    /// under the same ckey the day the server moves. Names that already have an account are left alone.
    /// </summary>
    private static int ImportPlayers(AccountStore store, AuthConfig cfg, bool dryRun) {
        var (address, port, database, login, password) = cfg.LoadGameDb();
        var ckeys = new List<string>();
        using (var game = new MySqlConnection($"Server={address};Port={port};Database={database};User ID={login};Password={password};")) {
            try {
                game.Open();
            } catch (MySqlException e) {
                throw new InvalidOperationException(
                    $"cannot reach the game database {address}:{port}/{database} named in config\\dbconfig.txt ({e.Message})");
            }
            using var command = game.CreateCommand();
            command.CommandText = "SELECT DISTINCT ckey FROM ss13_player WHERE ckey <> '' ORDER BY ckey";
            using var reader = command.ExecuteReader();
            while (reader.Read())
                ckeys.Add(reader.GetString(0));
        }

        // The one-time passwords go to a file under data/auth (never tracked by git), not to the
        // console, so a redirect into the repository cannot happen by accident.
        var sheet = dryRun ? null : Path.Combine(cfg.RootDir, "data", "auth", $"import-players-{DateTime.UtcNow:yyyyMMdd-HHmmss}.txt");
        using var passwords = sheet is null ? null : new StreamWriter(File.Open(sheet, FileMode.CreateNew), Encoding.ASCII);
        passwords?.WriteLine("# username password   -- hand each line to its player, then delete this file");

        int created = 0, existing = 0, invalid = 0;
        foreach (var ckey in ckeys) {
            if (!Accounts.ValidUsername(ckey, out _)) { invalid++; Console.Error.WriteLine($"skipped {ckey}: not a valid username"); continue; }
            if (store.FindByName(ckey) is not null) { existing++; continue; }
            if (dryRun) { Console.WriteLine($"would create {ckey}"); created++; continue; }
            var generated = Passwords.Generate();
            store.Create(ckey, Passwords.Hash(generated), null);
            passwords!.WriteLine($"{ckey} {generated}");
            created++;
        }
        Console.Error.WriteLine($"{ckeys.Count} ckeys in {database}.ss13_player: {created} {(dryRun ? "to create" : "created")}, {existing} already had an account, {invalid} skipped");
        if (sheet is not null)
            Console.Error.WriteLine($"passwords written to {sheet} (gitignored); hand them out, then delete the file");
        return 0;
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
        Console.Error.WriteLine("       FS13.Auth import-players [--dry-run]     one account per ckey in the game's ss13_player table");
        Console.Error.WriteLine("       FS13.Auth backup [file]                  every account, sign-in and name claim into one file (default backups/accounts_<time>.json)");
        Console.Error.WriteLine("       FS13.Auth restore <file> --yes           put a backup file back; the store as it was is saved first");
        Console.Error.WriteLine("       FS13.Auth bans list | unban <ban id|name|ip> | add-ip <ip> --reason <text> [--minutes <n>]");
        return 2;
    }
}
