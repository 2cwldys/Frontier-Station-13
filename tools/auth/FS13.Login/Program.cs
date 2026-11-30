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
// Anything not given is read from fs13-login.txt beside the program (AUTH, SS14_AUTH, SERVER,
// CLIENT, CLIENT_URL lines), then asked for. The login token is kept in the user's profile so the
// password is asked about once a month, not once per session; --forget drops it.
//
// Updates: the game's own content (icons, sounds, interface) is streamed by the server at connect,
// so the folder a player keeps is only the engine client, which changes rarely. A server started
// by the repository's scripts advertises the client build it belongs to as build.fork_id
// ("fs13-<engine commit>") in /info; when that differs from client\client-version.txt and
// fs13-login.txt names a CLIENT_URL, the new client zip is downloaded and swapped in before the
// client starts. No launcher, no patcher.

using System.Diagnostics;
using System.IO.Compression;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Text.Json;
using System.Text.Json.Nodes;

var options = Options.Parse(args);
var http = new HttpClient { Timeout = TimeSpan.FromSeconds(20) };

if (options.Forget) {
    TokenCache.Delete();
    Console.WriteLine("Saved login dropped.");
    if (args.Length == 1)
        return 0;
}

// ---- 0. which account, which account server ----
// A saved login decides by itself; otherwise the player picks once: FS13 account, SS14 account,
// or a new FS13 account. --ss14 / --register answer the question from the command line.
var cached = TokenCache.Load();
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
    Console.WriteLine("Sign in with:");
    Console.WriteLine("  1) a Frontier Station 13 account");
    Console.WriteLine("  2) a Space Station 14 account");
    Console.WriteLine("  3) a new Frontier Station 13 account (create one now)");
    var choice = Ask("Choice (1/2/3)");
    if (choice == "2") {
        authUrl = options.Ss14Auth;
    } else {
        authUrl = options.Auth ?? Ask("FS13 account server (e.g. https://auth.example.org/)");
        register = choice == "3";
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
    if (await Ping(http, authUrl, cached.Token)) {
        login = cached;
        if (cached.ExpireTime - DateTimeOffset.UtcNow < TimeSpan.FromDays(15))
            login = await Refresh(http, authUrl, cached) ?? cached;
        Console.WriteLine($"Signed in as {login.Username} (saved login).");
    } else {
        TokenCache.Delete();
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
    TokenCache.Save(login);
    Console.WriteLine($"Signed in as {login.Username}{(isSs14 ? " (Space Station 14 account)" : "")}.");
}

// ---- 2. the game server's public key and client version, from its status endpoint, like the launcher does ----
string? serverPublicKey = null;
string? serverClientVersion = null;
try {
    var info = await http.GetFromJsonAsync<JsonNode>($"http://{server}/info");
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
    Console.WriteLine($"Could not read http://{server}/info ({e.Message}); connecting anyway, the client will take the key from the server.");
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
        Console.WriteLine("No OpenDreamClient found (client\\ beside this program, an engine checkout, or --client <path>); the login itself worked. To start a client by hand:");
    foreach (var (key, value) in env)
        Console.WriteLine($"set {key}={value}");
    Console.WriteLine($"OpenDreamClient {string.Join(' ', clientArgs)}");
    return client is null ? Fail(2) : 0;
}

var start = ClientLocator.StartInfo(client, clientArgs);
foreach (var (key, value) in env)
    start.Environment[key] = value;
Console.WriteLine($"Starting {start.FileName} {string.Join(' ', start.ArgumentList)}");
using var process = Process.Start(start);
if (process is null) {
    Console.Error.WriteLine("The client did not start.");
    return Fail(3);
}
if (options.Headless) {
    process.WaitForExit();
    return process.ExitCode;
}
return 0;

// ---------------------------------------------------------------------------------------------

static string Ask(string prompt) {
    Console.Write($"{prompt}: ");
    return Console.ReadLine()?.Trim() ?? "";
}

static string WithSlash(string url) => url.EndsWith('/') ? url : url + "/";

/// <summary>Started by double-click, the console closes with the program: keep an error readable.</summary>
static int Fail(int code) {
    if (!Console.IsInputRedirected && !Console.IsOutputRedirected) {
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

static async Task<bool> Ping(HttpClient http, string authUrl, string token) {
    try {
        using var request = new HttpRequestMessage(HttpMethod.Get, authUrl + "api/auth/ping");
        request.Headers.Authorization = new AuthenticationHeaderValue("SS14Auth", token);
        using var response = await http.SendAsync(request);
        return response.IsSuccessStatusCode;
    } catch (Exception) {
        return false;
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
    using var response = await http.PostAsJsonAsync(authUrl + "api/auth/register", new { username, email = "", password });
    if (response.IsSuccessStatusCode)
        return true;
    var body = response.Content.Headers.ContentLength > 0 ? await response.Content.ReadFromJsonAsync<JsonNode>() : null;
    var errors = body?["errors"]?.AsArray().Select(e => e?.GetValue<string>()) ?? [];
    Console.Error.WriteLine($"Registration refused ({(int)response.StatusCode}): {string.Join(" ", errors)}");
    return false;
}

sealed record Login(string Auth, string Username, Guid UserId, string Token, DateTimeOffset ExpireTime);

sealed record Options(string? Auth, bool AuthFromCommandLine, string Ss14Auth, bool Ss14, string? Server, string? Username, string? Password, string? Tfa, string? Client,
    string? ClientUrl, bool Register, bool Headless, bool PrintEnv, bool Forget, bool NoUpdate, bool ForceUpdate) {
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
            args.Contains("--no-update"), args.Contains("--update"));
    }

    /// <summary>KEY value lines from fs13-login.txt beside the program, so a packaged download needs no typing.</summary>
    private static Dictionary<string, string> Defaults() {
        var result = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
        var path = Path.Combine(AppContext.BaseDirectory, "fs13-login.txt");
        if (!File.Exists(path))
            return result;
        foreach (var raw in File.ReadAllLines(path)) {
            var line = raw.Trim();
            if (line.Length == 0 || line[0] == '#') continue;
            var split = line.IndexOfAny([' ', '\t']);
            if (split > 0)
                result[line[..split]] = line[(split + 1)..].Trim();
        }
        return result;
    }
}

static class TokenCache {
    private static string Path => System.IO.Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "FS13", "login.json");

    public static Login? Load() {
        try { return File.Exists(Path) ? JsonSerializer.Deserialize<Login>(File.ReadAllText(Path)) : null; }
        catch (Exception) { return null; }
    }

    public static void Save(Login login) {
        Directory.CreateDirectory(System.IO.Path.GetDirectoryName(Path)!);
        File.WriteAllText(Path, JsonSerializer.Serialize(login));
    }

    public static void Delete() {
        if (File.Exists(Path))
            File.Delete(Path);
    }
}

static class ClientLocator {
    /// <summary>The client folder of a packaged download: "client" beside this program.</summary>
    public static string PackagedClientDir => Path.Combine(AppContext.BaseDirectory, "client");

    /// <summary>OpenDreamClient in the packaged client folder beside this program, or in an engine checkout next to the game repo (development).</summary>
    public static string? Find() {
        var here = AppContext.BaseDirectory;
        var candidates = new List<string> {
            Path.Combine(PackagedClientDir, "OpenDreamClient.exe"),
            Path.Combine(PackagedClientDir, "OpenDreamClient"),
            Path.Combine(PackagedClientDir, "OpenDreamClient.dll"),
            Path.Combine(PackagedClientDir, "Robust.Client.exe"),
            Path.Combine(PackagedClientDir, "Robust.Client"),
            Path.Combine(here, "OpenDreamClient.exe"),
            Path.Combine(here, "OpenDreamClient"),
            Path.Combine(here, "OpenDreamClient.dll"),
        };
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

    public static ProcessStartInfo StartInfo(string client, List<string> clientArgs) {
        var start = new ProcessStartInfo { UseShellExecute = false };
        if (client.EndsWith(".dll", StringComparison.OrdinalIgnoreCase)) {
            start.FileName = Environment.GetEnvironmentVariable("DOTNET_EXE") ?? "dotnet";
            start.ArgumentList.Add(client);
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

/// <summary>Replaces the packaged client folder with the zip the server was built for.</summary>
static class ClientUpdater {
    public static async Task<string?> Install(HttpClient http, string url, string version) {
        var target = ClientLocator.PackagedClientDir;
        var staging = target + ".new";
        var previous = target + ".old";
        var zip = Path.Combine(Path.GetTempPath(), $"fs13-client-{Guid.NewGuid():N}.zip");
        try {
            using (var download = new HttpClient { Timeout = TimeSpan.FromMinutes(10) }) {
                using var response = await download.GetAsync(url, HttpCompletionOption.ResponseHeadersRead);
                response.EnsureSuccessStatusCode();
                await using var file = File.Create(zip);
                await response.Content.CopyToAsync(file);
            }
            if (Directory.Exists(staging))
                Directory.Delete(staging, true);
            ZipFile.ExtractToDirectory(zip, staging);
            // The zip holds either the client files directly or a single top folder (client/) around them.
            var root = staging;
            var entries = Directory.GetFileSystemEntries(staging);
            if (entries.Length == 1 && Directory.Exists(entries[0]))
                root = entries[0];
            var exe = new[] { "OpenDreamClient.exe", "OpenDreamClient", "OpenDreamClient.dll", "Robust.Client.exe", "Robust.Client" }.Select(n => Path.Combine(root, n)).FirstOrDefault(File.Exists);
            if (exe is null) {
                Console.Error.WriteLine("The downloaded zip has no OpenDreamClient in it.");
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
            if (File.Exists(zip))
                File.Delete(zip);
        }
    }
}
