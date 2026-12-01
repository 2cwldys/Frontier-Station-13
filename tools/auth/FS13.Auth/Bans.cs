using System.Globalization;
using System.Net;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using MySqlConnector;

/// <summary>
/// The game's bans from the console, with or without the server running:
///   bans list
///   bans unban &lt;ban id | name | ip&gt; [--reason &lt;text&gt;]
///   bans add-ip &lt;ip&gt; --reason &lt;text&gt; [--minutes &lt;n&gt;]
/// It works on the store the game uses, chosen the same way, by BAN_LEGACY_SYSTEM in config/config.txt:
///   on:  the ban file of an OpenDream server, data/banlist_opendream.sav (code/modules/admin/NewBan.dm).
///        The running server keeps its own copy and writes it back, so stop the server before a change.
///        A BYOND server's data/banlist.bdb is BYOND's own format and is not read here.
///   off: the ss13_ban table in the game database (config/dbconfig.txt). The game reads it at every
///        connection, so a change takes effect at once.
/// --file or --database picks a store regardless of config.txt.
/// </summary>
static class Bans {
    private const string BanFile = "data/banlist_opendream.sav";

    public static int Run(string[] positional, string[] args, AuthConfig cfg) {
        var action = positional.FirstOrDefault() ?? "";
        var target = positional.Skip(1).FirstOrDefault();
        var reason = Cli.Value(args, "--reason");
        var minutesText = Cli.Value(args, "--minutes");
        var minutes = 0;
        if (minutesText is not null && (!int.TryParse(minutesText, out minutes) || minutes < 0))
            return Fail("--minutes takes a whole number of minutes (0 or none = permanent).");

        var useFile = args.Contains("--file") || (!args.Contains("--database") && LegacyBanSystemOn(cfg));
        var where = useFile ? $"ban file {Path.Combine(cfg.RootDir, BanFile)} (BAN_LEGACY_SYSTEM on)" : "game database, table ss13_ban (BAN_LEGACY_SYSTEM off)";
        Console.Error.WriteLine($"bans: {where}");

        switch (action) {
            case "list":
                return useFile ? FileList(cfg) : DbList(cfg);
            case "unban":
                if (string.IsNullOrWhiteSpace(target)) return Usage();
                return useFile ? FileUnban(cfg, target) : DbUnban(cfg, target, reason);
            case "add-ip":
                if (string.IsNullOrWhiteSpace(target)) return Usage();
                if (!IPAddress.TryParse(target, out var ip)) return Fail($"{target} is not an IP address.");
                if (string.IsNullOrWhiteSpace(reason)) return Fail("add-ip needs --reason <text>: players see it when they are refused.");
                return useFile ? FileAddIp(cfg, ip.ToString(), reason, minutes) : DbAddIp(cfg, ip.ToString(), reason, minutes);
            default:
                return Usage();
        }
    }

    /// <summary>BAN_LEGACY_SYSTEM switched on in config/config.txt, read the way the game reads it.</summary>
    private static bool LegacyBanSystemOn(AuthConfig cfg) {
        var path = Path.Combine(cfg.RootDir, "config", "config.txt");
        if (!File.Exists(path)) return false;
        foreach (var raw in File.ReadLines(path)) {
            var line = raw.Trim();
            if (line.StartsWith('#')) continue;
            var key = line.Split(new[] { ' ', '\t' }, 2)[0];
            if (key.Equals("BAN_LEGACY_SYSTEM", StringComparison.OrdinalIgnoreCase)) return true;
        }
        return false;
    }

    private static string Ckey(string name) =>
        new string(name.ToLowerInvariant().Where(char.IsAsciiLetterOrDigit).ToArray());

    // ---- the game database (ss13_ban) ----

    // The ban types that refuse a connection (IsBanned.dm); job bans are not listed or touched.
    private const string ActiveFullBan =
        "isnull(unbanned) AND (bantype = 'PERMABAN' OR (bantype = 'TEMPBAN' AND expiration_time > Now()))";

    private static MySqlConnection OpenGameDb(AuthConfig cfg) {
        var (address, port, database, login, password) = cfg.LoadGameDb();
        var connection = new MySqlConnection($"Server={address};Port={port};Database={database};User ID={login};Password={password};");
        try {
            connection.Open();
        } catch (MySqlException e) {
            connection.Dispose();
            throw new InvalidOperationException($"cannot reach the game database {address}:{port}/{database} named in config/dbconfig.txt ({e.Message})");
        }
        return connection;
    }

    private static int DbList(AuthConfig cfg) {
        using var db = OpenGameDb(cfg);
        using var command = db.CreateCommand();
        command.CommandText = "SELECT id, bantype, ckey, ip, computerid, a_ckey, bantime, expiration_time, reason FROM ss13_ban WHERE " +
                              ActiveFullBan + " ORDER BY id";
        using var reader = command.ExecuteReader();
        var count = 0;
        while (reader.Read()) {
            count++;
            var permanent = reader.GetString(1) == "PERMABAN";
            Console.WriteLine($"#{reader.GetValue(0)}  {Text(reader, 2, "(no name)"),-24} ip {Text(reader, 3, "-"),-16} by {Text(reader, 5, "?")} on {Text(reader, 6, "?")}  " +
                              (permanent ? "permanent" : $"until {Text(reader, 7, "?")}"));
            Console.WriteLine($"      {Text(reader, 8, "")}");
        }
        Console.WriteLine($"{count} active ban(s). Lift one with: bans unban <#id, name or ip>");
        return 0;
    }

    private static string Text(MySqlDataReader reader, int column, string empty) {
        if (reader.IsDBNull(column)) return empty;
        var value = Convert.ToString(reader.GetValue(column), CultureInfo.InvariantCulture) ?? "";
        return value.Length == 0 ? empty : value;
    }

    private static int DbUnban(AuthConfig cfg, string target, string? reason) {
        using var db = OpenGameDb(cfg);
        using var command = db.CreateCommand();
        string match;
        var id = target.TrimStart('#');
        if (long.TryParse(id, out var banId)) {
            match = "id = @target";
            command.Parameters.AddWithValue("@target", banId);
        } else if (IPAddress.TryParse(target, out var ip)) {
            match = "ip = @target";
            command.Parameters.AddWithValue("@target", ip.ToString());
        } else {
            match = "ckey = @target";
            command.Parameters.AddWithValue("@target", Ckey(target));
        }
        // The fields the game's own unban writes (DB_ban_unban_by_id, DB ban/functions.dm).
        command.CommandText = "UPDATE ss13_ban SET unbanned = 1, unbanned_datetime = Now(), unbanned_ckey = 'console', " +
                              "unbanned_computerid = '', unbanned_ip = '127.0.0.1', unbanned_reason = @reason " +
                              $"WHERE {match} AND {ActiveFullBan}";
        command.Parameters.AddWithValue("@reason", reason ?? "lifted from the console (auth-admin bans unban)");
        var lifted = command.ExecuteNonQuery();
        if (lifted == 0) return Fail($"No active ban matches {target}. See: bans list");
        Console.WriteLine($"lifted {lifted} ban(s) matching {target}; it takes effect at the next connection");
        return 0;
    }

    private static int DbAddIp(AuthConfig cfg, string ip, string reason, int minutes) {
        using var db = OpenGameDb(cfg);
        using var command = db.CreateCommand();
        // The columns the game's own ban fills (DB_ban_record, DB ban/functions.dm), with no name or
        // computer ID: IsBanned.dm refuses anyone whose address matches.
        command.CommandText =
            "INSERT INTO ss13_ban (`bantime`,`serverip`,`game_id`,`bantype`,`reason`,`job`,`duration`,`rounds`,`expiration_time`,`ckey`,`computerid`,`ip`," +
            "`a_ckey`,`a_computerid`,`a_ip`,`who`,`adminwho`,`edits`,`unbanned`,`unbanned_datetime`,`unbanned_ckey`,`unbanned_computerid`,`unbanned_ip`) " +
            "VALUES (Now(), '', '', @type, @reason, '', @duration, 0, Now() + INTERVAL @duration MINUTE, '', '', @ip, " +
            "'console', '', '127.0.0.1', '', '', '', null, null, null, null, null)";
        command.Parameters.AddWithValue("@type", minutes > 0 ? "TEMPBAN" : "PERMABAN");
        command.Parameters.AddWithValue("@reason", reason);
        command.Parameters.AddWithValue("@duration", minutes);
        command.Parameters.AddWithValue("@ip", ip);
        command.ExecuteNonQuery();
        Console.WriteLine($"banned {ip} {(minutes > 0 ? $"for {minutes} minutes" : "permanently")} (#{command.LastInsertedId}); it takes effect at the next connection");
        return 0;
    }

    // ---- the ban file (OpenDream savefile JSON) ----
    // Layout written by OpenDream (DreamObjectSavefile.cs): every node is {"$type": "dir"|"primitive", ...,
    // "_nodes": {children}}, a primitive's "Value" is {"Type": 1 string | 2 number | 4 null, "Value": ...}.
    // The game keeps one folder per ban under /base, named <ckey><computer id>, holding key, id, ip,
    // reason, bannedby, temp and minutes (AddBan, NewBan.dm).

    private static string FilePath(AuthConfig cfg) => Path.Combine(cfg.RootDir, BanFile);

    private static JsonObject LoadFile(AuthConfig cfg) {
        var path = FilePath(cfg);
        if (!File.Exists(path))
            return Dir();
        var root = JsonNode.Parse(File.ReadAllText(path, Encoding.UTF8)) as JsonObject;
        if (root?["$type"]?.GetValue<string>() != "dir")
            throw new InvalidOperationException($"{path} is not an OpenDream savefile.");
        return root;
    }

    private static void SaveFile(AuthConfig cfg, JsonObject root) {
        var path = FilePath(cfg);
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        var temp = path + ".tmp";
        File.WriteAllText(temp, root.ToJsonString(), new UTF8Encoding(false));
        File.Move(temp, path, overwrite: true);
        Console.Error.WriteLine("A server that is running keeps its own copy of the ban file and writes it back: " +
                                "restart it now if one is, or the change is lost (in game: the Unban Panel).");
    }

    private static JsonObject Dir() => new() { ["$type"] = "dir", ["_nodes"] = new JsonObject() };

    private static JsonObject Primitive(string? text) => new() {
        ["$type"] = "primitive",
        ["Value"] = text is null ? new JsonObject { ["Type"] = 4, ["Value"] = null } : new JsonObject { ["Type"] = 1, ["Value"] = text },
        ["_nodes"] = new JsonObject(),
    };

    private static JsonObject Primitive(double number) => new() {
        ["$type"] = "primitive",
        ["Value"] = new JsonObject { ["Type"] = 2, ["Value"] = number },
        ["_nodes"] = new JsonObject(),
    };

    private static JsonObject BaseFolder(JsonObject root) {
        var nodes = (JsonObject) root["_nodes"]!;
        if (nodes["base"] is not JsonObject folder) {
            folder = Dir();
            nodes["base"] = folder;
        }
        return (JsonObject) folder["_nodes"]!;
    }

    private static string? Field(JsonNode? ban, string name) {
        var value = ban?["_nodes"]?[name]?["Value"];
        var raw = value?["Value"];
        if (raw is null) return null;
        return raw.GetValueKind() == JsonValueKind.Number
            ? raw.GetValue<double>().ToString(CultureInfo.InvariantCulture)
            : raw.GetValue<string>();
    }

    /// <summary>Minutes since 2000-01-01, the game's clock for temporary bans (UpdateTime, NewBan.dm).</summary>
    private static double NowMinutes() => (DateTime.UtcNow - new DateTime(2000, 1, 1, 0, 0, 0, DateTimeKind.Utc)).TotalMinutes;

    private static int FileList(AuthConfig cfg) {
        var bans = BaseFolder(LoadFile(cfg));
        var count = 0;
        foreach (var (folder, ban) in bans) {
            count++;
            var temporary = Field(ban, "temp") is { } temp && temp != "0";
            var until = "permanent";
            if (temporary && double.TryParse(Field(ban, "minutes"), NumberStyles.Float, CultureInfo.InvariantCulture, out var end)) {
                var left = end - NowMinutes();
                until = left <= 0 ? "expired" : $"{Math.Ceiling(left)} minutes left";
            }
            Console.WriteLine($"{folder,-32} name {Field(ban, "key") ?? "-",-24} ip {Field(ban, "ip") ?? "-",-16} by {Field(ban, "bannedby") ?? "?"}  {until}");
            Console.WriteLine($"      {Field(ban, "reason")}");
        }
        Console.WriteLine($"{count} ban(s). Lift one with: bans unban <entry, name or ip>");
        return 0;
    }

    private static int FileUnban(AuthConfig cfg, string target) {
        var root = LoadFile(cfg);
        var bans = BaseFolder(root);
        var ckey = Ckey(target);
        var matching = bans.Where(entry => entry.Key == target || Field(entry.Value, "key") == ckey || Field(entry.Value, "ip") == target)
            .Select(entry => entry.Key).ToList();
        if (matching.Count == 0) return Fail($"No ban matches {target}. See: bans list");
        foreach (var folder in matching)
            bans.Remove(folder);
        SaveFile(cfg, root);
        Console.WriteLine($"lifted {matching.Count} ban(s) matching {target}: {string.Join(", ", matching)}");
        return 0;
    }

    private static int FileAddIp(AuthConfig cfg, string ip, string reason, int minutes) {
        var root = LoadFile(cfg);
        var bans = BaseFolder(root);
        // The game drops an entry without a key or an id as invalid (ClearTempbans), so an address ban
        // gets a key no player can have: a ckey has letters and digits only, never an underscore.
        var key = "ipban_" + new string(ip.Select(c => char.IsAsciiLetterOrDigit(c) ? c : '_').ToArray());
        if (bans.ContainsKey(key + "ipban")) return Fail($"{ip} is already banned in this file.");
        var ban = Dir();
        var fields = (JsonObject) ban["_nodes"]!;
        fields["key"] = Primitive(key);
        fields["id"] = Primitive("ipban");
        fields["ip"] = Primitive(ip);
        fields["reason"] = Primitive(reason);
        fields["bannedby"] = Primitive("console");
        fields["temp"] = Primitive(minutes > 0 ? 1 : 0);
        if (minutes > 0)
            fields["minutes"] = Primitive(Math.Floor(NowMinutes()) + minutes);
        bans[key + "ipban"] = ban;
        SaveFile(cfg, root);
        Console.WriteLine($"banned {ip} {(minutes > 0 ? $"for {minutes} minutes" : "permanently")} (entry {key}ipban)");
        return 0;
    }

    private static int Fail(string message) {
        Console.Error.WriteLine(message);
        return 1;
    }

    private static int Usage() {
        Console.Error.WriteLine("usage: FS13.Auth bans list");
        Console.Error.WriteLine("       FS13.Auth bans unban <ban id | name | ip> [--reason <text>]");
        Console.Error.WriteLine("       FS13.Auth bans add-ip <ip> --reason <text> [--minutes <n>]   (no --minutes: permanent)");
        Console.Error.WriteLine("       add --file or --database to pick the store instead of BAN_LEGACY_SYSTEM in config/config.txt");
        return 1;
    }
}
