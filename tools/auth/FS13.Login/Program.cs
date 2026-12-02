// FS13 login tool: what the Space Station 14 launcher does for one player, as a small console
// program. It signs in against an account server (the FS13 account service, tools/auth/FS13.Auth,
// or Space Station 14's own with --ss14), asks the game server for its public key, keeps the
// client folder current, hands the engine's client the login the way the launcher does
// (ROBUST_AUTH_* environment variables) and starts OpenDreamClient connected to the server.
//
//   FS13.Login [--auth <url> | --ss14] [--server <host:port>] [--username <name>] [--password <pw>]
//              [--tfa <code>] [--register] [--client <OpenDreamClient.exe or .dll>] [--headless]
//              [--print-env] [--forget] [--no-update] [--update]
//
// Anything not given is read from config.ini beside the program (AUTH, SS14_AUTH, SERVER,
// CLIENT, CLIENT_URL lines), then asked for. The login token is kept in the user's profile and
// renewed whenever it has less than 15 days left, so a player who plays every couple of weeks is
// not asked for the password again; --forget drops it.
//
// Updates: the game's own content (icons, sounds, interface) is streamed by the server at connect,
// so the folder a player keeps is only the engine client, which changes rarely. A server started
// by the repository's scripts advertises the client build it belongs to as build.fork_id
// ("fs13-<engine commit>") in /info; when that differs from client/client-version.txt and
// config.ini names a CLIENT_URL, the new client archive (a zip for Windows, a tar.gz for
// Linux) is downloaded and swapped in before the client starts. No launcher, no patcher.
//
// Before starting the client it checks what the client needs from the system: on Windows,
// Microsoft's Visual C++ runtime at the version client/requirements.txt names (it offers to
// install it); on Linux, the libraries install-dependencies.sh beside it lists. On Linux it also
// marks the client's programs executable, keeps the saved login readable by its owner only, and
// stays in the terminal until the game closes.

using System.Diagnostics;
using System.Formats.Tar;
using System.IO.Compression;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Nodes;

RunLog.Start();
var options = Options.Parse(args);
var interactive = !Console.IsInputRedirected && !options.Headless;
var http = new HttpClient { Timeout = TimeSpan.FromSeconds(20) };

if (options.Forget) {
    if (TokenCache.Load() is { } forgotten)
        await Logout(http, forgotten);
    TokenCache.Delete();
    Console.WriteLine("Saved login dropped.");
    if (args.Length == 1)
        return 0;
}

// ---- 0. which account, which account server ----
// A saved login decides by itself; otherwise the player picks once: FS13 account, SS14 account,
// or a new FS13 account. --ss14 / --register answer the question from the command line.
// REMEMBER = no in config.ini: nothing is kept on this computer; every start asks for the password.
if (!options.Remember)
    TokenCache.Delete();
var cached = options.Remember ? TokenCache.Load() : null;
if (cached is not null && interactive && options.Username is null && options.Password is null && !options.Register) {
    var kind = cached.Auth.Equals(options.Ss14Auth, StringComparison.OrdinalIgnoreCase) ? "Space Station 14 account" : $"account at {cached.Auth}";
    Console.WriteLine($"  Saved login   {cached.Username} ({kind})");
    Console.WriteLine();
    Console.WriteLine($"  Press Enter to play as {cached.Username},");
    Console.WriteLine("  or type F and press Enter to sign in with another account.");
    Console.Write("  > ");
    var choice = Console.ReadLine()?.Trim() ?? "";
    Console.WriteLine();
    if (choice.Equals("f", StringComparison.OrdinalIgnoreCase)) {
        await Logout(http, cached);
        TokenCache.Delete();
        cached = null;
        Console.WriteLine("  Saved login forgotten.");
        Console.WriteLine();
    }
}
var register = options.Register;
string? authUrl = null;
if (options.Ss14)
    authUrl = options.Ss14Auth;
else if (register)
    authUrl = options.Auth ?? Ask("FS13 account server (e.g. https://auth.example.org/)");
else if (cached is not null && (options.Auth is null || cached.Auth.Equals(WithSlash(options.Auth), StringComparison.OrdinalIgnoreCase) || cached.Auth.Equals(options.Ss14Auth, StringComparison.OrdinalIgnoreCase)))
    authUrl = cached.Auth;
else if (options.Auth is not null && (options.AuthFromCommandLine || options.Username is not null))
    authUrl = options.Auth;   // --auth or --username on the command line: no questions
else {
    // The menu in the order ACCOUNTS in config.ini gives (fs13, ss14 by default); Enter picks the first.
    var entries = new List<(string Label, string Kind)>();
    foreach (var kind in options.Accounts)
        entries.Add(kind == "ss14" ? ("a Space Station 14 account", "ss14") : ("a Frontier Station 13 account", "fs13"));
    if (options.Accounts.Contains("fs13"))
        entries.Add(("a new Frontier Station 13 account (create one now)", "new"));
    var picked = entries[0].Kind;
    if (entries.Count > 1) {
        Console.WriteLine("  Sign in with:");
        Console.WriteLine();
        for (var i = 0; i < entries.Count; i++)
            Console.WriteLine($"    {i + 1})  {entries[i].Label}");
        Console.WriteLine();
        var choice = Ask($"Choice (1-{entries.Count}, Enter = 1)");
        if (int.TryParse(choice, out var number) && number >= 1 && number <= entries.Count)
            picked = entries[number - 1].Kind;
    }
    if (picked == "ss14") {
        authUrl = options.Ss14Auth;
    } else {
        authUrl = options.Auth ?? Ask("FS13 account server (e.g. https://auth.example.org/)");
        register = picked == "new";
    }
}
authUrl = WithSlash(authUrl);
var isSs14 = authUrl.Equals(options.Ss14Auth, StringComparison.OrdinalIgnoreCase);

var server = options.Server ?? Ask("Game server (host:port, e.g. play.example.org:1212)");
if (!server.Contains(':'))
    server += ":1212";

// ---- 1. a valid login token: cached, refreshed, or freshly obtained ----
Login? login = null;
if (cached is not null && cached.Auth == authUrl && (options.Username is null || cached.Username.Equals(options.Username, StringComparison.OrdinalIgnoreCase))) {
    var valid = await Ping(http, authUrl, cached.Token);
    if (valid == true) {
        login = cached;
        if (cached.ExpireTime - DateTimeOffset.UtcNow < TimeSpan.FromDays(15))
            login = await Refresh(http, authUrl, cached) ?? cached;
        Console.WriteLine($"Signed in as {login.Username} (saved login).");
    } else if (valid == false) {
        Console.WriteLine("The saved login has expired or was revoked; sign in again.");
        TokenCache.Delete();
    } else {
        Console.Error.WriteLine($"Cannot reach the account server at {authUrl}. Is it running? (On the server's PC: scripts\\opendream\\auth-server.bat)");
        return Fail(1);
    }
}

if (login is null) {
    var username = options.Username ?? Ask(register ? "Choose a username (letters, digits, underscore; it is your in-game name)" : "Username");
    var password = options.Password ?? AskHidden(register ? "Choose a password (8 characters or more)" : "Password");
    if (register) {
        if (isSs14) {
            Console.Error.WriteLine("Space Station 14 accounts are created at spacestation14.com, not here.");
            return Fail(1);
        }
        if (!await Register(http, authUrl, username, password))
            return Fail(1);
        Console.WriteLine($"Account {username} created.");
    }
    login = await Authenticate(http, authUrl, username, password, options.Tfa);
    if (login is null)
        return Fail(1);
    if (options.Remember)
        TokenCache.Save(login);
    Console.WriteLine($"Signed in as {login.Username}{(isSs14 ? " (Space Station 14 account)" : "")}.");
}

// ---- 2. the game server's public key and client version, from its status endpoint, like the launcher does ----
string? serverPublicKey = null;
string? serverClientVersion = null;
try {
    // A server that has just finished booting can be busy for a minute or two and answer late: keep asking for up to
    // three minutes before giving up on it.
    JsonNode? info = null;
    var askUntil = DateTime.UtcNow.AddMinutes(3);
    for (var attempt = 1; ; attempt++) {
        try {
            info = await http.GetFromJsonAsync<JsonNode>($"http://{server}/info");
            break;
        } catch (Exception) when (DateTime.UtcNow < askUntil) {
            if (attempt == 1)
                Console.WriteLine($"The game server at {server} is not answering yet (busy, or still starting); trying again for up to 3 minutes...");
            await Task.Delay(TimeSpan.FromSeconds(5));
        }
    }
    var auth = info?["auth"];
    serverPublicKey = auth?["public_key"]?.GetValue<string>();
    var mode = auth?["mode"]?.GetValue<string>();
    // build.fork_id is ours to set (the engine fills build.version itself); the scripts set it to fs13-<engine commit>.
    var forkId = info?["build"]?["fork_id"]?.GetValue<string>();
    serverClientVersion = forkId is not null && forkId.StartsWith("fs13-", StringComparison.Ordinal) ? forkId : null;
    Console.WriteLine($"Server {server}: auth mode {mode ?? "?"}{(serverPublicKey is null ? ", no public key" : "")}{(serverClientVersion is null ? "" : $", client build {serverClientVersion}")}.");
    if (mode == "Disabled")
        Console.WriteLine("Note: this server does not check accounts; your name is whatever you typed.");
} catch (Exception e) {
    Console.WriteLine($"Cannot reach the game server at {server} ({e.Message}).");
    Console.WriteLine("Check the address: an OpenDream server uses port 1212 unless it was started with another (BYOND ports such as 27016 do not work), and it must be running.");
    if (interactive) {
        Console.Write("Start the game anyway? (y/N): ");
        var go = Console.ReadLine()?.Trim() ?? "";
        if (!go.StartsWith('y') && !go.StartsWith('Y'))
            return Fail(5);
    }
}

// ---- 3. the client folder, updated if the server was built for a newer one ----
var client = options.Client ?? ClientLocator.Find();
if (!options.NoUpdate && options.ClientUrl is not null) {
    var installed = ClientLocator.InstalledVersion(client);
    var wanted = options.ForceUpdate ? "(forced)" : serverClientVersion;
    if (!string.IsNullOrEmpty(wanted) && (options.ForceUpdate || client is null || installed != wanted)) {
        Console.WriteLine($"Client {(client is null ? "not installed" : $"version {installed ?? "unknown"}")}, server wants {wanted}: downloading {options.ClientUrl}");
        var updated = await ClientUpdater.Install(http, options.ClientUrl, wanted);
        if (updated is not null)
            client = updated;
        else
            Console.WriteLine("Update failed; starting the installed client anyway.");
    }
}

// ---- 4. start the client the way the launcher would ----
var env = new Dictionary<string, string> {
    ["ROBUST_AUTH_TOKEN"] = login.Token,
    ["ROBUST_AUTH_USERID"] = login.UserId.ToString(),
    ["ROBUST_AUTH_SERVER"] = authUrl,
};
if (serverPublicKey is not null)
    env["ROBUST_AUTH_PUBKEY"] = serverPublicKey;

var clientArgs = new List<string> { "--launcher", "--connect-address", server, "--ss14-address", $"ss14://{server}", "--username", login.Username };
if (options.Headless)
    clientArgs.Add("--headless");

if (options.PrintEnv || client is null) {
    if (client is null)
        Console.WriteLine("No OpenDreamClient found (the client folder beside this program, an engine checkout, or --client <path>); the login itself worked. To start a client by hand:");
    var setWord = OperatingSystem.IsWindows() ? "set" : "export";
    // The token signs the player in: these lines go to the screen only, never to fs13-login.log.
    foreach (var (key, value) in env)
        RunLog.ScreenOnly($"{setWord} {key}={value}");
    Console.WriteLine($"OpenDreamClient {string.Join(' ', clientArgs)}");
    return client is null ? Fail(2) : 0;
}

if (!options.Headless && !await SystemCheck.Run(http, client))
    return Fail(4);
ClientLocator.MakeRunnable(client);

var start = ClientLocator.StartInfo(client, clientArgs);
foreach (var (key, value) in env)
    start.Environment[key] = value;
Console.WriteLine($"Starting {start.FileName} {string.Join(' ', start.ArgumentList)}");
using var process = Process.Start(start);
if (process is null) {
    Console.Error.WriteLine("The client did not start.");
    return Fail(3);
}
if (options.Headless || !OperatingSystem.IsWindows()) {
    // Linux: the client was started from this terminal and writes its log to it; staying until it
    // closes keeps the shell prompt from coming back in the middle of the game's output.
    process.WaitForExit();
    if (process.ExitCode != 0 && !options.Headless)
        SystemCheck.ExplainCrash(client);
    return process.ExitCode;
}
return 0;

// ---------------------------------------------------------------------------------------------

static string Ask(string prompt) {
    Console.Write($"{prompt}: ");
    return Console.ReadLine()?.Trim() ?? "";
}

static string WithSlash(string url) => url.EndsWith('/') ? url : url + "/";

/// <summary>Started by double-click on Windows, the console closes with the program: keep an error readable.</summary>
static int Fail(int code) {
    if (RunLog.Path is not null)
        Console.WriteLine($"(Everything above is also in {RunLog.Path})");
    if (OperatingSystem.IsWindows() && !Console.IsInputRedirected && !Console.IsOutputRedirected) {
        Console.WriteLine("Press Enter to close.");
        Console.ReadLine();
    }
    return code;
}

static string AskHidden(string prompt) {
    Console.Write($"{prompt}: ");
    var password = "";
    while (true) {
        var key = Console.ReadKey(intercept: true);
        if (key.Key == ConsoleKey.Enter) break;
        if (key.Key == ConsoleKey.Backspace) { if (password.Length > 0) password = password[..^1]; continue; }
        if (!char.IsControl(key.KeyChar)) password += key.KeyChar;
    }
    Console.WriteLine();
    return password;
}

/// <summary>True: the token is valid. False: the account server refused it. Null: the server could not be asked.</summary>
static async Task<bool?> Ping(HttpClient http, string authUrl, string token) {
    try {
        using var request = new HttpRequestMessage(HttpMethod.Get, authUrl + "api/auth/ping");
        request.Headers.Authorization = new AuthenticationHeaderValue("SS14Auth", token);
        using var response = await http.SendAsync(request);
        if (response.IsSuccessStatusCode)
            return true;
        return response.StatusCode is System.Net.HttpStatusCode.Unauthorized or System.Net.HttpStatusCode.Forbidden ? false : null;
    } catch (Exception) {
        return null;
    }
}

/// <summary>Ends the session on the account server too, so a forgotten token stops working anywhere it was copied.</summary>
static async Task Logout(HttpClient http, Login login) {
    try {
        using var response = await http.PostAsJsonAsync(login.Auth + "api/auth/logout", new { token = login.Token });
    } catch (Exception) {
        // the account server is unreachable: the token still expires by itself
    }
}

static async Task<Login?> Refresh(HttpClient http, string authUrl, Login current) {
    try {
        using var response = await http.PostAsJsonAsync(authUrl + "api/auth/refresh", new { token = current.Token });
        if (!response.IsSuccessStatusCode)
            return null;
        var body = await response.Content.ReadFromJsonAsync<JsonNode>();
        var refreshed = current with { Token = body!["newToken"]!.GetValue<string>(), ExpireTime = body["expireTime"]!.GetValue<DateTimeOffset>() };
        TokenCache.Save(refreshed);
        return refreshed;
    } catch (Exception) {
        return null;
    }
}

static async Task<Login?> Authenticate(HttpClient http, string authUrl, string username, string password, string? tfaCode) {
    for (var attempt = 0; attempt < 2; attempt++) {
        HttpResponseMessage response;
        try {
            response = await http.PostAsJsonAsync(authUrl + "api/auth/authenticate", new { username, password, tfaCode });
        } catch (Exception e) {
            Console.Error.WriteLine($"Cannot reach the account server at {authUrl}: {e.Message}");
            return null;
        }
        using (response) {
            if (response.IsSuccessStatusCode) {
                var body = await response.Content.ReadFromJsonAsync<JsonNode>();
                return new Login(authUrl, body!["username"]!.GetValue<string>(), body["userId"]!.GetValue<Guid>(),
                    body["token"]!.GetValue<string>(), body["expireTime"]!.GetValue<DateTimeOffset>());
            }
            if (response.StatusCode != System.Net.HttpStatusCode.Unauthorized) {
                Console.Error.WriteLine($"Sign-in failed: the account server answered {(int)response.StatusCode} {response.ReasonPhrase}.");
                return null;
            }
            var deny = await response.Content.ReadFromJsonAsync<JsonNode>();
            var code = deny?["code"]?.GetValue<string>() ?? "InvalidCredentials";
            if (code == "TfaRequired" && attempt == 0) {
                // Space Station 14 accounts may have two-factor sign-in on; one code, one retry.
                tfaCode = Ask("Two-factor code");
                continue;
            }
            var errors = deny?["errors"]?.AsArray().Select(e => e?.GetValue<string>()).Where(s => !string.IsNullOrEmpty(s)) ?? [];
            Console.Error.WriteLine($"Sign-in refused ({code}): {string.Join(" ", errors)}");
            return null;
        }
    }
    return null;
}

static async Task<bool> Register(HttpClient http, string authUrl, string username, string password) {
    HttpResponseMessage response;
    try {
        response = await http.PostAsJsonAsync(authUrl + "api/auth/register", new { username, email = "", password });
    } catch (Exception e) {
        Console.Error.WriteLine($"Cannot reach the account server at {authUrl}: {e.Message}");
        return false;
    }
    using var _ = response;
    if (response.IsSuccessStatusCode)
        return true;
    var body = response.Content.Headers.ContentLength > 0 ? await response.Content.ReadFromJsonAsync<JsonNode>() : null;
    var errors = body?["errors"]?.AsArray().Select(e => e?.GetValue<string>()) ?? [];
    Console.Error.WriteLine($"Registration refused ({(int)response.StatusCode}): {string.Join(" ", errors)}");
    return false;
}

sealed record Login(string Auth, string Username, Guid UserId, string Token, DateTimeOffset ExpireTime);

sealed record Options(string? Auth, bool AuthFromCommandLine, string Ss14Auth, bool Ss14, string? Server, string? Username, string? Password, string? Tfa, string? Client,
    string? ClientUrl, bool Register, bool Headless, bool PrintEnv, bool Forget, bool NoUpdate, bool ForceUpdate, bool Remember, string[] Accounts) {
    private const string DefaultSs14Auth = "https://auth.spacestation14.com/";

    public static Options Parse(string[] args) {
        string? Value(string name) { var i = Array.IndexOf(args, name); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
        var file = Defaults();
        return new Options(
            Value("--auth") ?? Environment.GetEnvironmentVariable("FS13_AUTH_URL") ?? file.GetValueOrDefault("AUTH"),
            Value("--auth") is not null,
            file.GetValueOrDefault("SS14_AUTH") ?? DefaultSs14Auth,
            args.Contains("--ss14"),
            Value("--server") ?? Environment.GetEnvironmentVariable("FS13_SERVER") ?? file.GetValueOrDefault("SERVER"),
            Value("--username"), Value("--password"), Value("--tfa"),
            Value("--client") ?? Environment.GetEnvironmentVariable("FS13_CLIENT") ?? file.GetValueOrDefault("CLIENT"),
            file.GetValueOrDefault("CLIENT_URL"),
            args.Contains("--register"), args.Contains("--headless"), args.Contains("--print-env"), args.Contains("--forget"),
            args.Contains("--no-update"), args.Contains("--update"),
            !(file.GetValueOrDefault("REMEMBER") is { } remember && (remember.Equals("no", StringComparison.OrdinalIgnoreCase) || remember.Equals("off", StringComparison.OrdinalIgnoreCase) || remember.Equals("false", StringComparison.OrdinalIgnoreCase) || remember == "0")),
            AccountOrder(file.GetValueOrDefault("ACCOUNTS")));
    }

    /// <summary>ACCOUNTS: fs13 and ss14 in the order the sign-in menu lists them; anything else is ignored.</summary>
    private static string[] AccountOrder(string? value) {
        var order = (value ?? "").ToLowerInvariant().Split([',', ' ', '\t'], StringSplitOptions.RemoveEmptyEntries)
            .Where(k => k is "fs13" or "ss14").Distinct().ToArray();
        return order.Length > 0 ? order : ["fs13", "ss14"];
    }

    /// <summary>
    /// The settings beside the program, so a packaged download needs no typing: config.ini ("KEY = value";
    /// lines starting with ; or # are off), or fs13-login.txt ("KEY value") from packages made before it.
    /// </summary>
    private static Dictionary<string, string> Defaults() {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var path = new[] { "config.ini", "fs13-login.txt" }.Select(n => Path.Combine(AppContext.BaseDirectory, n)).FirstOrDefault(File.Exists);
        if (path is null)
            return result;
        foreach (var raw in File.ReadAllLines(path)) {
            var line = raw.Trim();
            if (line.Length == 0 || line[0] is '#' or ';' or '[') continue;
            var split = line.IndexOfAny(['=', ' ', '\t']);
            if (split <= 0) continue;
            var value = line[(split + 1)..].Trim().TrimStart('=').Trim();
            if (value.Length > 0)
                result[line[..split].Trim()] = value;
        }
        return result;
    }
}

static class TokenCache {
    private static string Path => System.IO.Path.Combine(DataDir(), "FS13", "login.json");

    /// <summary>
    /// %LOCALAPPDATA% on Windows, ~/.local/share (or $XDG_DATA_HOME) on Linux. GetFolderPath returns "" for
    /// a folder that does not exist yet, which a fresh Linux account may lack, and the login would then land
    /// in whatever folder FS13.Login was started from: so the folder is created when it is missing.
    /// </summary>
    private static string DataDir() {
        var dir = Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.Create);
        if (!string.IsNullOrEmpty(dir))
            return dir;
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        return string.IsNullOrEmpty(home) ? AppContext.BaseDirectory : System.IO.Path.Combine(home, ".local", "share");
    }

    public static Login? Load() {
        try { return File.Exists(Path) ? JsonSerializer.Deserialize<Login>(File.ReadAllText(Path)) : null; }
        catch (Exception) { return null; }
    }

    public static void Save(Login login) {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
        var json = JsonSerializer.Serialize(login);
        if (OperatingSystem.IsWindows()) {
            File.WriteAllText(Path, json);
            return;
        }
        // The token signs the player in: on Linux only its owner may read it, from the moment it exists.
        const UnixFileMode ownerOnly = UnixFileMode.UserRead | UnixFileMode.UserWrite;
        using (var stream = new FileStream(Path, new FileStreamOptions { Mode = FileMode.Create, Access = FileAccess.Write, UnixCreateMode = ownerOnly }))
        using (var writer = new StreamWriter(stream))
            writer.Write(json);
        File.SetUnixFileMode(Path, ownerOnly);   // a file saved by an older version keeps its mode otherwise
    }

    public static void Delete() {
        if (File.Exists(Path))
            File.Delete(Path);
    }
}

static class ClientLocator {
    /// <summary>The client folder of a packaged download: "client" beside this program.</summary>
    public static string PackagedClientDir => Path.Combine(AppContext.BaseDirectory, "client");

    /// <summary>
    /// The program a packaged client starts with, in the order to look for it. In a packaged
    /// (FullRelease) client Robust.Client is the program; the OpenDreamClient.dll beside it is the
    /// game's client code, loaded by Robust.Client, and has no entry point of its own.
    /// </summary>
    public static readonly string[] PackagedPrograms = ["Robust.Client.exe", "Robust.Client"];

    /// <summary>The packaged client folder beside this program, or an engine checkout next to the game repo (development).</summary>
    public static string? Find() {
        var here = AppContext.BaseDirectory;
        var candidates = PackagedPrograms.Select(name => Path.Combine(PackagedClientDir, name)).ToList();
        candidates.AddRange([
            // a development build: OpenDreamClient is the program there
            Path.Combine(here, "OpenDreamClient.exe"),
            Path.Combine(here, "OpenDreamClient"),
            Path.Combine(here, "OpenDreamClient.dll"),
        ]);
        var env = Environment.GetEnvironmentVariable("OPENDREAM_BIN_DIR");
        if (!string.IsNullOrEmpty(env))
            candidates.Add(Path.Combine(env, "Content.Client", "OpenDreamClient.dll"));
        // tools/auth/bin/FS13.Login -> repo root -> engine submodule, or the sibling engine checkout
        var repoRoot = Path.GetFullPath(Path.Combine(here, "..", "..", "..", ".."));
        candidates.Add(Path.Combine(repoRoot, "engine", "bin", "Content.Client", "OpenDreamClient.dll"));
        candidates.Add(Path.Combine(repoRoot, "..", "Frontier-Station-13-OpenDream", "bin", "Content.Client", "OpenDreamClient.dll"));
        candidates.Add(Path.Combine(repoRoot, "..", "OpenDream", "bin", "Content.Client", "OpenDreamClient.dll"));
        return candidates.Select(Path.GetFullPath).FirstOrDefault(File.Exists);
    }

    /// <summary>client-version.txt beside the client, written by export-opendream (the engine fork commit it was built from).</summary>
    public static string? InstalledVersion(string? client) {
        if (client is null)
            return null;
        var marker = Path.Combine(Path.GetDirectoryName(client)!, "client-version.txt");
        return File.Exists(marker) ? File.ReadAllText(marker).Trim() : null;
    }

    /// <summary>
    /// Linux starts a program only when its execute permission is set. The tar.gz packages keep it,
    /// but a folder unpacked by a tool that drops permissions (or a zip made on Windows) loses it, so
    /// set it on the client and on the embedded browser's helper process before starting them.
    /// </summary>
    public static void MakeRunnable(string client) {
        if (OperatingSystem.IsWindows())
            return;
        var dir = Path.GetDirectoryName(client)!;
        string[] programs = [client, Path.Combine(dir, "Robust.Client"), Path.Combine(dir, "Robust.Client.WebView")];
        foreach (var path in programs.Distinct()) {
            if (path.EndsWith(".dll", StringComparison.OrdinalIgnoreCase) || !File.Exists(path))
                continue;
            try {
                var mode = File.GetUnixFileMode(path);
                var wanted = mode | UnixFileMode.UserExecute
                    | ((mode & UnixFileMode.GroupRead) != 0 ? UnixFileMode.GroupExecute : UnixFileMode.None)
                    | ((mode & UnixFileMode.OtherRead) != 0 ? UnixFileMode.OtherExecute : UnixFileMode.None);
                if (wanted != mode)
                    File.SetUnixFileMode(path, wanted);
            } catch (Exception e) when (e is IOException or UnauthorizedAccessException) {
                Console.Error.WriteLine($"Cannot mark {path} executable ({e.Message}); run: chmod +x \"{path}\"");
            }
        }
    }

    /// <summary>The folder on PATH that holds a program ("dotnet" or "dotnet.exe"), or null.</summary>
    private static string? FindOnPath(string program) {
        var names = OperatingSystem.IsWindows() && !program.EndsWith(".exe", StringComparison.OrdinalIgnoreCase)
            ? new[] { program + ".exe", program }
            : new[] { program };
        foreach (var dir in (Environment.GetEnvironmentVariable("PATH") ?? "").Split(Path.PathSeparator, StringSplitOptions.RemoveEmptyEntries)) {
            foreach (var name in names) {
                try {
                    if (File.Exists(Path.Combine(dir.Trim(), name)))
                        return dir.Trim();
                } catch (ArgumentException) {
                    // a malformed PATH entry
                }
            }
        }

        return null;
    }

    public static ProcessStartInfo StartInfo(string client, List<string> clientArgs) {
        var start = new ProcessStartInfo { UseShellExecute = false };
        if (client.EndsWith(".dll", StringComparison.OrdinalIgnoreCase)) {
            start.FileName = Environment.GetEnvironmentVariable("DOTNET_EXE") ?? "dotnet";
            start.ArgumentList.Add(client);
            // The client's helper programs (its embedded browser) are separate executables that look for .NET
            // through DOTNET_ROOT; without it Windows shows "you must install .NET" although dotnet runs the
            // client itself. Point it at the dotnet in use when nothing else has set it.
            if (string.IsNullOrEmpty(Environment.GetEnvironmentVariable("DOTNET_ROOT"))) {
                var dotnetDir = Path.IsPathRooted(start.FileName) ? Path.GetDirectoryName(start.FileName) : FindOnPath(start.FileName);
                if (!string.IsNullOrEmpty(dotnetDir))
                    start.Environment["DOTNET_ROOT"] = dotnetDir;
            }
        } else {
            start.FileName = client;
        }
        foreach (var arg in clientArgs)
            start.ArgumentList.Add(arg);
        // A development build lives in <engine>/bin/Content.Client and runs from <engine>; a packaged
        // client runs from its own folder in self-contained mode (resources and user data beside it).
        var dir = Path.GetDirectoryName(client)!;
        if (dir.EndsWith(Path.Combine("bin", "Content.Client"), StringComparison.OrdinalIgnoreCase)) {
            start.WorkingDirectory = Path.GetFullPath(Path.Combine(dir, "..", ".."));
        } else {
            start.WorkingDirectory = dir;
            start.ArgumentList.Add("--self-contained");
        }
        return start;
    }
}

/// <summary>Replaces the packaged client folder with the archive the server was built for.</summary>
static class ClientUpdater {
    public static async Task<string?> Install(HttpClient http, string url, string version) {
        var target = ClientLocator.PackagedClientDir;
        var staging = target + ".new";
        var previous = target + ".old";
        var archive = Path.Combine(Path.GetTempPath(), $"fs13-client-{Guid.NewGuid():N}.download");
        try {
            using (var download = new HttpClient { Timeout = TimeSpan.FromMinutes(10) }) {
                using var response = await download.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
                response.EnsureSuccessStatusCode();
                await using var file = File.Create(archive);
                await response.Content.CopyToAsync(file);
            }
            if (Directory.Exists(staging))
                Directory.Delete(staging, true);
            Extract(archive, staging);
            // The archive holds either the client files directly or a single top folder (client/) around them.
            var root = staging;
            var entries = Directory.GetFileSystemEntries(staging);
            if (entries.Length == 1 && Directory.Exists(entries[0]))
                root = entries[0];
            var exe = ClientLocator.PackagedPrograms.Select(n => Path.Combine(root, n)).FirstOrDefault(File.Exists);
            if (exe is null) {
                Console.Error.WriteLine("The downloaded update has no client program in it.");
                return null;
            }
            if (!File.Exists(Path.Combine(root, "client-version.txt")))
                File.WriteAllText(Path.Combine(root, "client-version.txt"), version);

            if (Directory.Exists(previous))
                Directory.Delete(previous, true);
            if (Directory.Exists(target))
                Directory.Move(target, previous);
            Directory.Move(root, target);
            if (Directory.Exists(staging))
                Directory.Delete(staging, true);
            if (Directory.Exists(previous))
                Directory.Delete(previous, true);
            Console.WriteLine($"Client updated to {File.ReadAllText(Path.Combine(target, "client-version.txt")).Trim()}.");
            return Path.Combine(target, Path.GetFileName(exe));
        } catch (Exception e) {
            Console.Error.WriteLine($"Client update failed: {e.Message}");
            return null;
        } finally {
            if (File.Exists(archive))
                File.Delete(archive);
        }
    }

    /// <summary>
    /// A zip (the Windows packages) or a tar.gz (the Linux packages, whose entries carry the execute
    /// permission the client's programs need), told apart by the gzip signature.
    /// </summary>
    private static void Extract(string archive, string destination) {
        Directory.CreateDirectory(destination);
        using var stream = File.OpenRead(archive);
        var gzip = stream.ReadByte() == 0x1F && stream.ReadByte() == 0x8B;
        stream.Position = 0;
        if (gzip) {
            using var tar = new GZipStream(stream, CompressionMode.Decompress);
            TarFile.ExtractToDirectory(tar, destination, overwriteFiles: true);
        } else {
            ZipFile.ExtractToDirectory(stream, destination);
        }
    }
}

/// <summary>
/// What the client needs from the system, checked before it starts. Windows: Microsoft's Visual C++
/// runtime, which the engine's native libraries (SDL3, OpenAL, FreeType, ...) are linked against, at
/// least the version client/requirements.txt names (VCRUNTIME, written by make-client-package from
/// the libraries' toolset); it offers to install it. Linux: the libraries install-dependencies.sh
/// beside this program lists; it offers to run that script.
/// </summary>
static class SystemCheck {
    private const string VcRedistUrl = "https://aka.ms/vs/17/release/vc_redist.x64.exe";

    /// <summary>False when the player chose not to start the game.</summary>
    public static async Task<bool> Run(HttpClient http, string client) {
        try {
            if (OperatingSystem.IsWindows())
                return await CheckVcRuntime(client);
            if (OperatingSystem.IsLinux())
                return CheckLinuxLibraries();
        } catch (Exception e) {
            Console.Error.WriteLine($"Could not check the system for the game's requirements ({e.Message}); starting anyway.");
        }
        return true;
    }

    /// <summary>After the client exited with an error: the usual cause on Linux.</summary>
    public static void ExplainCrash(string client) {
        Console.Error.WriteLine("The game closed with an error. If the lines above name a missing library (a .so file),");
        Console.Error.WriteLine("run ./install-dependencies.sh beside FS13.Login, then start FS13.Login again.");
    }

    // ---- Windows: Visual C++ runtime ----

    private static async Task<bool> CheckVcRuntime(string client) {
        var required = Requirement(client, "VCRUNTIME");
        if (required is null || !Version.TryParse(required, out var minimum))
            return true;
        var installed = VcRuntimeVersion();
        if (installed is not null && installed >= minimum)
            return true;

        Console.WriteLine();
        Console.WriteLine(installed is null
            ? $"The game needs Microsoft's Visual C++ Redistributable (x64), {minimum} or newer, and it is not installed."
            : $"The game needs Microsoft's Visual C++ Redistributable (x64), {minimum} or newer; this PC has {installed}.");
        if (Console.IsInputRedirected) {
            Console.WriteLine($"Install it from {VcRedistUrl}");
            return true;
        }
        var answer = Prompt("Download it from Microsoft and install it now? Windows asks for permission first. (Y/n)");
        if (answer.Length > 0 && !answer.StartsWith('y') && !answer.StartsWith('Y')) {
            Console.WriteLine($"Starting without it. If the game does not open, install {VcRedistUrl}");
            return true;
        }

        var installer = Path.Combine(Path.GetTempPath(), $"vc_redist-{Guid.NewGuid():N}.x64.exe");
        try {
            Console.WriteLine($"Downloading {VcRedistUrl}");
            using (var download = new HttpClient { Timeout = TimeSpan.FromMinutes(10) })
            using (var response = await download.GetAsync(VcRedistUrl, HttpCompletionOption.ResponseHeadersRead)) {
                response.EnsureSuccessStatusCode();
                await using var file = File.Create(installer);
                await response.Content.CopyToAsync(file);
            }
            // "runas" brings up the Windows permission prompt; /passive shows Microsoft's progress window only.
            using var setup = Process.Start(new ProcessStartInfo(installer, "/install /passive /norestart") { UseShellExecute = true, Verb = "runas" });
            setup?.WaitForExit();
            // 0 installed, 3010 installed (restart pending), 1638 a newer version was already there.
            var code = setup?.ExitCode ?? -1;
            installed = VcRuntimeVersion();
            if (installed is not null && installed >= minimum)
                Console.WriteLine($"Visual C++ Redistributable {installed} installed.");
            else
                Console.WriteLine($"The installer ended with code {code} and the runtime is still missing; install it by hand: {VcRedistUrl}");
        } catch (System.ComponentModel.Win32Exception e) when (e.NativeErrorCode == 1223) {
            Console.WriteLine($"Installation cancelled. If the game does not open, install {VcRedistUrl}");
        } catch (Exception e) {
            Console.WriteLine($"Installing it failed ({e.Message}); install it by hand: {VcRedistUrl}");
        } finally {
            try { File.Delete(installer); } catch (Exception) { }
        }
        return true;
    }

    /// <summary>The oldest of the runtime's DLLs in System32, which is where the client loads them from; null if one is missing.</summary>
    private static Version? VcRuntimeVersion() {
        Version? oldest = null;
        foreach (var dll in new[] { "vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll" }) {
            var path = Path.Combine(Environment.SystemDirectory, dll);
            if (!File.Exists(path))
                return null;
            var info = FileVersionInfo.GetVersionInfo(path);
            var version = new Version(info.FileMajorPart, info.FileMinorPart, info.FileBuildPart);
            if (oldest is null || version < oldest)
                oldest = version;
        }
        return oldest;
    }

    /// <summary>A "KEY value" line of requirements.txt beside the client, which make-client-package writes.</summary>
    private static string? Requirement(string client, string key) {
        var path = Path.Combine(Path.GetDirectoryName(client)!, "requirements.txt");
        if (!File.Exists(path))
            return null;
        foreach (var raw in File.ReadAllLines(path)) {
            var line = raw.Trim();
            if (line.StartsWith(key + " ", StringComparison.OrdinalIgnoreCase))
                return line[(key.Length + 1)..].Trim();
        }
        return null;
    }

    // ---- Linux: system libraries ----

    private static bool CheckLinuxLibraries() {
        var script = Path.Combine(AppContext.BaseDirectory, "install-dependencies.sh");
        if (!File.Exists(script))
            return true;
        var (code, report) = RunScript(script, "--check", capture: true);
        if (code != 1)
            return true;   // 0: everything there; anything else: the script could not tell

        Console.WriteLine();
        Console.Write(report);
        if (Console.IsInputRedirected) {
            Console.WriteLine("Install them with ./install-dependencies.sh beside FS13.Login.");
            return true;
        }
        var answer = Prompt("Install them now? This runs ./install-dependencies.sh, which asks for your password (sudo). (Y/n)");
        if (answer.Length == 0 || answer.StartsWith('y') || answer.StartsWith('Y')) {
            RunScript(script, null, capture: false);
            if (RunScript(script, "--check", capture: true).Code == 0)
                return true;
            Console.WriteLine("Some libraries are still missing (see above).");
        }
        answer = Prompt("Start the game anyway? (y/N)");
        return answer.StartsWith('y') || answer.StartsWith('Y');
    }

    private static (int Code, string Output) RunScript(string script, string? argument, bool capture) {
        var start = new ProcessStartInfo("/bin/sh") { UseShellExecute = false, RedirectStandardOutput = capture };
        start.ArgumentList.Add(script);
        if (argument is not null)
            start.ArgumentList.Add(argument);
        using var process = Process.Start(start)!;
        var output = capture ? process.StandardOutput.ReadToEnd() : "";
        process.WaitForExit();
        return (process.ExitCode, output);
    }

    private static string Prompt(string text) {
        Console.Write($"{text}: ");
        return Console.ReadLine()?.Trim() ?? "";
    }
}

/// <summary>
/// Everything FS13.Login prints also goes to fs13-login.log beside it (or in the user's FS13 data folder
/// when that folder is not writable), so a message is still readable after the window closes. Passwords
/// are never printed, so they never reach the log. A crash is printed and, on Windows, waits for Enter.
/// </summary>
static class RunLog {
    public static string? Path { get; private set; }
    private static TextWriter? _screen;

    /// <summary>A line for the screen only, kept out of the log file (secrets).</summary>
    public static void ScreenOnly(string line) => (_screen ?? Console.Out).WriteLine(line);

    public static void Start() {
        foreach (var dir in new[] { AppContext.BaseDirectory, System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolderOption.Create), "FS13") }) {
            try {
                Directory.CreateDirectory(dir);
                var path = System.IO.Path.Combine(dir, "fs13-login.log");
                var file = new StreamWriter(path, append: false) { AutoFlush = true };
                file.WriteLine($"FS13.Login {DateTime.Now:yyyy-MM-dd HH:mm:ss}");
                _screen = Console.Out;
                Console.SetOut(new Tee(Console.Out, file));
                Console.SetError(new Tee(Console.Error, file));
                Path = path;
                break;
            } catch (Exception) {
                // not writable: try the next folder, or run without a log
            }
        }
        AppDomain.CurrentDomain.UnhandledException += (_, e) => {
            Console.Error.WriteLine($"FS13.Login stopped with an error: {(e.ExceptionObject as Exception)?.Message ?? e.ExceptionObject.ToString()}");
            if (Path is not null)
                Console.Error.WriteLine($"(The details are in {Path})");
            if (e.ExceptionObject is Exception ex && Path is not null) {
                try { File.AppendAllText(Path, ex.ToString() + Environment.NewLine); } catch (Exception) { }
            }
            if (OperatingSystem.IsWindows() && !Console.IsInputRedirected) {
                Console.Error.WriteLine("Press Enter to close.");
                Console.ReadLine();
            }
        };
    }

    private sealed class Tee(TextWriter screen, TextWriter file) : TextWriter {
        public override System.Text.Encoding Encoding => screen.Encoding;
        public override void Write(char value) { screen.Write(value); file.Write(value); }
        public override void Write(string? value) { screen.Write(value); file.Write(value); }
        public override void WriteLine(string? value) { screen.WriteLine(value); file.WriteLine(value); }
        public override void Flush() { screen.Flush(); file.Flush(); }
    }
}
