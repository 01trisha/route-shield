using System.Net;
using System.Net.NetworkInformation;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using Microsoft.Win32;
using Timer = System.Windows.Forms.Timer;

namespace RouteShield;

internal sealed class Monitor : IDisposable
{
    private readonly Connection connection;
    private readonly Preferences preferences;
    private readonly SynchronizationContext ui;
    private readonly AddressBaseline baseline = new();
    private readonly Diagnostics diagnostics;
    internal bool Enabled => periodic.Enabled;
    internal void CheckNow() => _ = Check(networkEvent: false);
    private readonly Timer periodic = new() { Interval = 15000 };
    private readonly Timer debounce = new() { Interval = 200 };
    private readonly Timer retry = new() { Interval = 750 };
    private readonly RouteCallback routeCallback;
    private readonly IntPtr routeHandle;
    private readonly PowerNotifications power;
    private CancellationTokenSource? active;
    private long lastProbe;
    private bool disposed, checkingProcesses;

    internal event Action<Addresses>? Refreshed;
    internal event Func<Addresses, DateTimeOffset, Task<AppClosingResult[]>, Task>? Changed;
    internal event Action<AppClosingResult[]>? SleepClosed;

    internal Monitor(Connection connection, Preferences preferences, SynchronizationContext ui, Diagnostics? diagnostics = null)
    {
        this.connection = connection;
        this.preferences = preferences;
        this.ui = ui;
        this.diagnostics = diagnostics ?? new Diagnostics(preferences);
        periodic.Tick += Periodic;
        debounce.Tick += (_, _) => { debounce.Stop(); _ = Check(networkEvent: true); };
        retry.Tick += (_, _) => { retry.Stop(); _ = Check(networkEvent: false); };
        routeCallback = (_, _, _) => PostChange();
        try { NotifyRouteChange2(0, routeCallback, IntPtr.Zero, false, out routeHandle); }
        catch (EntryPointNotFoundException) { }
        NetworkChange.NetworkAddressChanged += AddressChanged;
        power = new PowerNotifications(CloseForSleep, PostChange);
        if (!power.Registered) SystemEvents.PowerModeChanged += PowerChanged;
    }

    internal void Apply(bool refresh = false)
    {
        bool enabled = preferences.WelcomeCompleted && (preferences.Notify || preferences.ForceClose);
        bool wasEnabled = periodic.Enabled;
        periodic.Enabled = enabled;
        if (!enabled)
        {
            debounce.Stop();
            retry.Stop();
            active?.Cancel();
            baseline.Reset();
            diagnostics.Checking = diagnostics.Rechecking = false;
        }
        else if (!wasEnabled || refresh) _ = Check(networkEvent: false);
    }

    private async void Periodic(object? sender, EventArgs args)
    {
        if (active is not null || debounce.Enabled || checkingProcesses) return;
        var elapsed = Environment.TickCount64 - lastProbe;
        if (elapsed >= 120000)
        {
            await Check(networkEvent: false);
            return;
        }
        if (elapsed < 15000 || !preferences.ForceClose || preferences.Apps.Count == 0) return;
        var rules = preferences.ActiveClosingRules(ipChange: true);
        var apps = preferences.Apps.Where(app => rules.ContainsKey(app.Id)).ToArray();
        if (apps.Length == 0) return;
        checkingProcesses = true;
        try
        {
            if (await Task.Run(() => WindowsApps.IsAnyRunning(apps)) && preferences.ForceClose &&
                Environment.TickCount64 - lastProbe >= 15000)
                await Check(networkEvent: false);
        }
        finally { checkingProcesses = false; }
    }

    private void AddressChanged(object? sender, EventArgs args) => PostChange();
    private void PowerChanged(object sender, PowerModeChangedEventArgs args)
    {
        if (args.Mode == PowerModes.Resume) PostChange();
        if (args.Mode == PowerModes.Suspend)
            ui.Send(_ => CloseForSleep(), null);
    }

    internal void CloseForSleep()
    {
        if (disposed || !preferences.WelcomeCompleted || !preferences.CloseOnSleep) return;
        var apps = preferences.Apps.ToArray();
        var rules = preferences.ActiveClosingRules(ipChange: false);
        if (rules.Count == 0) return;
        diagnostics.Record("Computer going to sleep", "Уход в сон");
        _ = CloseForSleepAsync(apps, rules);
    }

    private async Task CloseForSleepAsync(TrackedApp[] apps, Dictionary<Guid, CloseMode> rules)
    {
        // Send requests before returning to Windows' suspend handler. Wait for confirmation asynchronously.
        var results = await WindowsApps.Close(apps, rules, LogRequests);
        if (!disposed)
        {
            LogResults(results);
            SleepClosed?.Invoke(results);
        }
    }

    private void LogRequests(int count) =>
        diagnostics.Record($"Closing requests: {count}", $"Запросов на закрытие: {count}");

    private void LogResults(AppClosingResult[] results)
    {
        if (results.Length == 0) return;
        int confirmed = results.Count(result => result.Outcome == ClosingOutcome.Closed);
        int remaining = results.Length - confirmed;
        diagnostics.Record($"Closing: {confirmed} confirmed, {remaining} unconfirmed",
            $"Закрытие: завершено {confirmed}, не подтверждено {remaining}");
    }

    private async Task<AppClosingResult[]> CloseAfterIPChange()
    {
        var apps = preferences.Apps.ToArray();
        var rules = preferences.ActiveClosingRules(ipChange: true);
        if (rules.Count == 0) return [];
        var results = await Task.Run(() => WindowsApps.Close(apps, rules, count =>
            ui.Post(_ => { if (!disposed) LogRequests(count); }, null)));
        if (!disposed) LogResults(results);
        return results;
    }

    private void PostChange() => ui.Post(_ =>
    {
        if (disposed || !periodic.Enabled || debounce.Enabled) return;
        diagnostics.Rechecking = true;
        diagnostics.Record("Network change or wake", "Изменение сети или выход из сна");
        active?.Cancel();
        active = null;
        retry.Stop();
        debounce.Interval = (int)Math.Max(200, 500 - (Environment.TickCount64 - lastProbe));
        debounce.Start();
    }, null);

    private async Task Check(bool networkEvent)
    {
        if (disposed || !periodic.Enabled || active is not null || debounce.Enabled) return;

        using var source = new CancellationTokenSource();
        active = source;
        lastProbe = Environment.TickCount64;
        diagnostics.Checking = true;
        diagnostics.Record("IP check started", "Начата проверка IP");
        Task<AppClosingResult[]>? close = null;
        IPAddress? changed4 = null, changed6 = null;
        DateTimeOffset changedAt = default;
        try
        {
            async Task<IPAddress?> Sample(AddressFamily family)
            {
                var address = await connection.Probe(family, source.Token);
                source.Token.ThrowIfCancellationRequested();
                diagnostics.Sample(family == AddressFamily.InterNetwork, address);
                if (!baseline.Changed(address)) return address;
                if (family == AddressFamily.InterNetwork) changed4 = address;
                else changed6 = address;
                if (close is null)
                {
                    changedAt = DateTimeOffset.Now;
                    diagnostics.Record("IP change confirmed", "Подтверждена смена IP");
                    close = CloseAfterIPChange();
                }
                return address;
            }

            var four = Sample(AddressFamily.InterNetwork);
            var six = Sample(AddressFamily.InterNetworkV6);
            await Task.WhenAll(four, six);
            source.Token.ThrowIfCancellationRequested();
            Refreshed?.Invoke(new(await four, await six));
            if (close is null && networkEvent) retry.Start();
        }
        catch (OperationCanceledException) when (source.IsCancellationRequested) { }
        finally
        {
            if (ReferenceEquals(active, source))
            {
                active = null;
                diagnostics.Checking = diagnostics.Rechecking = false;
                diagnostics.Refresh();
            }
        }

        if (!disposed && close is not null && Changed is not null)
            await Changed(new(changed4, changed6), changedAt, close);
    }

    public void Dispose()
    {
        disposed = true;
        NetworkChange.NetworkAddressChanged -= AddressChanged;
        if (!power.Registered) SystemEvents.PowerModeChanged -= PowerChanged;
        power.Dispose();
        if (routeHandle != IntPtr.Zero) CancelMibChangeNotify2(routeHandle);
        active?.Cancel();
        periodic.Dispose();
        debounce.Dispose();
        retry.Dispose();
    }

    private sealed class PowerNotifications : NativeWindow, IDisposable
    {
        private readonly Action suspend, resume;
        private readonly IntPtr registration;
        internal bool Registered => registration != IntPtr.Zero;

        internal PowerNotifications(Action suspend, Action resume)
        {
            this.suspend = suspend;
            this.resume = resume;
            CreateHandle(new CreateParams());
            try { registration = RegisterSuspendResumeNotification(Handle, 0); }
            catch (EntryPointNotFoundException) { }
            if (!Registered) DestroyHandle();
        }

        protected override void WndProc(ref Message message)
        {
            const int powerBroadcast = 0x218;
            const int suspendEvent = 0x4;
            const int automaticResumeEvent = 0x12;
            if (message.Msg == powerBroadcast)
            {
                if (message.WParam == suspendEvent) suspend();
                if (message.WParam == automaticResumeEvent) resume();
            }
            base.WndProc(ref message);
        }

        public void Dispose()
        {
            if (!Registered) return;
            UnregisterSuspendResumeNotification(registration);
            DestroyHandle();
        }

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr RegisterSuspendResumeNotification(IntPtr recipient, uint flags);
        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool UnregisterSuspendResumeNotification(IntPtr registration);
    }

    private delegate void RouteCallback(IntPtr context, IntPtr row, uint type);
    [DllImport("iphlpapi.dll")]
    private static extern uint NotifyRouteChange2(ushort family, RouteCallback callback, IntPtr context,
        [MarshalAs(UnmanagedType.U1)] bool initial, out IntPtr handle);
    [DllImport("iphlpapi.dll")]
    private static extern uint CancelMibChangeNotify2(IntPtr handle);
}
