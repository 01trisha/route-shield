using System.Text.Json;

namespace RouteShield;

internal enum CloseMode { Emergency, Safe, Individual }

internal sealed record AppClosingRule(bool Enabled = false, CloseMode Mode = CloseMode.Safe);

internal enum NotificationDetails { Address, Country, Both }

internal sealed record TrackedApp(Guid Id, string Name, string Path, string Arguments, string WorkingDirectory, string IconPath, int IconIndex);

internal sealed class Preferences
{
    internal static string Folder => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Route Shield");
    internal static string FilePath => Path.Combine(Folder, "settings.json");

    public bool WelcomeCompleted { get; set; }
    public string? LastSeenAppVersion { get; set; }
    public string Language { get; set; } = System.Globalization.CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "ru" ? "ru" : "en";
    public bool ShowIPv4 { get; set; } = true;
    public bool ShowIPv6 { get; set; } = true;
    public bool ShowCountry { get; set; } = true;
    public bool MaskAddresses { get; set; }
    public Dictionary<Guid, AppClosingRule> IPClosingRules { get; set; } = [];
    public Dictionary<Guid, AppClosingRule> SleepClosingRules { get; set; } = [];
    public bool Notify { get; set; }
    public bool ForceClose { get; set; }
    public bool CloseOnSleep { get; set; }
    public CloseMode SleepClosingMode { get; set; }
    public CloseMode ClosingMode { get; set; }
    public NotificationDetails Details { get; set; }
    public DateTimeOffset LastUpdateCheck { get; set; }
    public string? LastNotifiedTag { get; set; }
    public DateTimeOffset LastUpdateNotice { get; set; }
    public string? LatestUpdateTag { get; set; }
    public string? DismissedUpdateTag { get; set; }
    public List<TrackedApp> Apps { get; set; } = [];

    internal static Preferences Load()
    {
        if (!File.Exists(FilePath)) return new();
        var settings = JsonSerializer.Deserialize<Preferences>(File.ReadAllText(FilePath))
            ?? throw new JsonException("Missing settings object.");
        if (settings.Apps is null || settings.Apps.Any(app => app is null || string.IsNullOrWhiteSpace(app.Path)))
            throw new JsonException("Invalid application list.");
        if (!Enum.IsDefined(settings.ClosingMode)) settings.ClosingMode = CloseMode.Emergency;
        if (!Enum.IsDefined(settings.SleepClosingMode)) settings.SleepClosingMode = CloseMode.Emergency;
        if (!Enum.IsDefined(settings.Details)) settings.Details = NotificationDetails.Address;
        settings.IPClosingRules = ValidateRules(settings.IPClosingRules);
        settings.SleepClosingRules = ValidateRules(settings.SleepClosingRules);
        return settings;
    }

    private static Dictionary<Guid, AppClosingRule> ValidateRules(Dictionary<Guid, AppClosingRule>? rules) =>
        rules?.Where(entry => entry.Value is not null && entry.Value.Mode is CloseMode.Safe or CloseMode.Emergency)
            .ToDictionary() ?? [];

    internal Dictionary<Guid, CloseMode> ActiveClosingRules(bool ipChange)
    {
        if (!(ipChange ? ForceClose : CloseOnSleep)) return [];
        var mode = ipChange ? ClosingMode : SleepClosingMode;
        if (mode != CloseMode.Individual) return Apps.ToDictionary(app => app.Id, _ => mode);
        var rules = ipChange ? IPClosingRules : SleepClosingRules;
        return Apps.Where(app => rules.TryGetValue(app.Id, out var item) && item.Enabled)
            .ToDictionary(app => app.Id, app => rules[app.Id].Mode);
    }

    internal void Save()
    {
        Directory.CreateDirectory(Folder);
        string pending = FilePath + ".tmp";
        File.WriteAllText(pending, JsonSerializer.Serialize(this, new JsonSerializerOptions { WriteIndented = true }));
        File.Move(pending, FilePath, overwrite: true);
    }

    internal string T(string english, string russian) => Language == "ru" ? russian : english;
}
