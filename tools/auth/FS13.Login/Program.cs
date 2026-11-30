// FS13 login tool: what the Space Station 14 launcher does for one player, as a small console
// program. It signs in against the FS13 account service (tools/auth/FS13.Auth), asks the game
// server for its public key, hands the engine's client the login the way the launcher does
// (ROBUST_AUTH_* environment variables) and starts OpenDreamClient connected to the server.
//
//   FS13.Login [--auth <url>] [--server <host:port>] [--username <name>] [--password <pw>]
//              [--register] [--client <OpenDreamClient.exe or .dll>] [--headless]
//              [--print-env] [--forget]
//
// Anything not given is read from fs13-login.txt beside the program (AUTH, SERVER, CLIENT
// lines), then asked for. The login token is kept in the user's profile so the password is
// asked once per month, not once per session; --forget drops it.

using System.Diagnostics;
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

var authUrl = options.Auth ?? Ask("Account server (e.g. https://auth.example.org/)");
if (!authUrl.EndsWith('/'))
    authUrl += "/";
var server = options.Server ?? Ask("Game server (host:port, e.g. play.example.org:1212)");
if (!server.Contains(':'))
    server += ":1212";

// ---- 1. a valid login token: cached, refreshed, or freshly obtained ----
Login? login = null;
var cached = TokenCache.Load();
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
    var username = options.Username ?? Ask("Username");
    var password = options.Password ?? AskHidden("Password");
    if (options.Register) {
        var registered = await Register(http, authUrl, username, password);
        if (!registered)
            return 1;
        Console.WriteLine($"Account {username} created.");
    }
    login = await Authenticate(http, authUrl, username, password);
    if (login is null)
        return 1;
    TokenCache.Save(login);
    Console.WriteLine($"Signed in as {login.Username}.");
}

// ---- 2. the game server's public key, from its status endpoint, like the launcher does ----
string? serverPublicKey = null;
try {
    var info = await http.GetFromJsonAsync<JsonNode>($"http://{server}/info");
    var auth = info?["auth"];
    serverPublicKey = auth?["public_key"]?.GetValue<string>();
    var mode = auth?["mode"]?.GetValue<string>();
    Console.WriteLine($"Server {server}: auth mode {mode ?? "?"}{(serverPublicKey is null ? ", no public key" : "")}.");
    if (mode == "Disabled")
        Console.WriteLine("Note: this server does not check accounts; your name is whatever you typed.");
} catch (Exception e) {
    Console.WriteLine($"Could not read http://{server}/info ({e.Message}); connecting anyway, the client will take the key from the server.");
}

// ---- 3. start the client the way the launcher would ----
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

var client = options.Client ?? ClientLocator.Find();
if (options.PrintEnv || client is null) {
    if (client is null)
        Console.WriteLine("No OpenDreamClient found beside this program or in an engine checkout; pass --client <path>. The login itself worked; to start the client by hand:");
    foreach (var (key, value) in env)
        Console.WriteLine($"set {key}={value}");
    Console.WriteLine($"OpenDreamClient {string.Join(' ', clientArgs)}");
    return client is null ? 2 : 0;
}

var start = ClientLocator.StartInfo(client, clientArgs);
foreach (var (key, value) in env)
    start.Environment[key] = value;
Console.WriteLine($"Starting {start.FileName} {start.Arguments}");
using var process = Process.Start(start);
if (process is null) {
    Console.Error.WriteLine("The client did not start.");
    return 3;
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

static async Task<Login?> Authenticate(HttpClient http, string authUrl, string username, string password) {
    HttpResponseMessage response;
    try {
        response = await http.PostAsJsonAsync(authUrl + "api/auth/authenticate", new { username, password });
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
        if (response.StatusCode == System.Net.HttpStatusCode.Unauthorized) {
            var body = await response.Content.ReadFromJsonAsync<JsonNode>();
            var code = body?["code"]?.GetValue<string>() ?? "InvalidCredentials";
            var errors = body?["errors"]?.AsArray().Select(e => e?.GetValue<string>()).Where(s => !string.IsNullOrEmpty(s)) ?? [];
            Console.Error.WriteLine($"Sign-in refused ({code}): {string.Join(" ", errors)}");
            return null;
        }
        Console.Error.WriteLine($"Sign-in failed: the account server answered {(int)response.StatusCode} {response.ReasonPhrase}.");
        return null;
    }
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

sealed record Options(string? Auth, string? Server, string? Username, string? Password, string? Client, bool Register, bool Headless, bool PrintEnv, bool Forget) {
    public static Options Parse(string[] args) {
        string? Value(string name) { var i = Array.IndexOf(args, name); return i >= 0 && i + 1 < args.Length ? args[i + 1] : null; }
        var file = Defaults();
        return new Options(
            Value("--auth") ?? Environment.GetEnvironmentVariable("FS13_AUTH_URL") ?? file.GetValueOrDefault("AUTH"),
            Value("--server") ?? Environment.GetEnvironmentVariable("FS13_SERVER") ?? file.GetValueOrDefault("SERVER"),
            Value("--username"), Value("--password"),
            Value("--client") ?? Environment.GetEnvironmentVariable("FS13_CLIENT") ?? file.GetValueOrDefault("CLIENT"),
            args.Contains("--register"), args.Contains("--headless"), args.Contains("--print-env"), args.Contains("--forget"));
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
    /// <summary>OpenDreamClient beside this program (a packaged download), or in an engine checkout next to the game repo (development).</summary>
    public static string? Find() {
        var here = AppContext.BaseDirectory;
        var candidates = new List<string> {
            Path.Combine(here, "OpenDreamClient.exe"),
            Path.Combine(here, "OpenDreamClient"),
            Path.Combine(here, "OpenDreamClient.dll"),
            Path.Combine(here, "OpenDreamClient", "OpenDreamClient.exe"),
            Path.Combine(here, "OpenDreamClient", "OpenDreamClient"),
        };
        var env = Environment.GetEnvironmentVariable("OPENDREAM_BIN_DIR");
        if (!string.IsNullOrEmpty(env))
            candidates.Add(Path.Combine(env, "Content.Client", "OpenDreamClient.dll"));
        // tools/auth/bin/FS13.Login -> repo root -> engine submodule, or the sibling engine checkout
        var repoRoot = Path.GetFullPath(Path.Combine(here, "..", "..", "..", ".."));
        candidates.Add(Path.Combine(repoRoot, "engine", "bin", "Content.Client", "OpenDreamClient.dll"));
        candidates.Add(Path.Combine(repoRoot, "..", "Frontier-Station-13-OpenDream", "bin", "Content.Client", "OpenDreamClient.dll"));
        return candidates.Select(Path.GetFullPath).FirstOrDefault(File.Exists);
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
        // A development build lives in <engine>/bin/Content.Client and must run from <engine>, where Resources/ is.
        var dir = Path.GetDirectoryName(client)!;
        start.WorkingDirectory = dir.EndsWith(Path.Combine("bin", "Content.Client"), StringComparison.OrdinalIgnoreCase)
            ? Path.GetFullPath(Path.Combine(dir, "..", ".."))
            : dir;
        return start;
    }
}
