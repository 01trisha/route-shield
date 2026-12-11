using System.Net;

namespace RouteShield;

internal sealed class Diagnostics(Preferences settings)
{
    private readonly Queue<string> journal = new(150);
    private DateTimeOffset? last4, last6;
    private bool failed4, failed6;
    internal bool Checking { get; set; }
    internal bool Rechecking { get; set; }
    internal event Action? Changed;
    internal void Refresh() => Changed?.Invoke();

    internal string Text => string.Join(Environment.NewLine, journal);
    private string T(string en, string ru) => settings.T(en, ru);

    // Keep addresses, application names and file paths out of the journal.
    internal void Record(string en, string ru)
    {
        if (journal.Count == 150) journal.Dequeue();
        journal.Enqueue(DateTimeOffset.Now.ToString("HH:mm:ss.fff") + "  " + T(en, ru));
        Changed?.Invoke();
    }

    internal void Sample(bool four, IPAddress? value)
    {
        var time = DateTimeOffset.Now;
        if (four)
        {
            failed4 = value is null;
            if (!failed4) last4 = time;
        }
        else
        {
            failed6 = value is null;
            if (!failed6) last6 = time;
        }
        string family = four ? "IPv4" : "IPv6";
        if (value is null) Record($"{family} · request failed", $"{family} · запрос не удался");
        else Record($"{family} · address received", $"{family} · адрес получен");
    }

    internal string Family(bool four)
    {
        var last = four ? last4 : last6;
        bool failed = four ? failed4 : failed6;
        string state = T("Not checked yet", "Ещё не проверен");
        if (last is { } time)
        {
            state = failed || DateTimeOffset.Now - time > TimeSpan.FromSeconds(150)
                ? T($"Stale · checked at {time:T}", $"Данные устарели · проверен в {time:T}")
                : T($"Checked at {time:T}", $"Проверен в {time:T}");
        }
        if (failed) state = last is null ? T("Unavailable", "Недоступен") : T("Unavailable · ", "Недоступен · ") + state;
        return (four ? "IPv4 · " : "IPv6 · ") + state;
    }
}
