using System.Drawing.Drawing2D;

namespace RouteShield;

internal abstract class ShieldWindow : Form
{
    protected readonly Preferences settings;

    protected ShieldWindow(Preferences settings, Icon artwork)
    {
        this.settings = settings;
        Text = "Route Shield";
        Icon = artwork;
        Font = new Font("Segoe UI", 10);
        AutoScaleMode = AutoScaleMode.Dpi;
        BackColor = SystemInformation.HighContrast ? SystemColors.Window : Color.FromArgb(247, 248, 250);
        ForeColor = SystemColors.WindowText;
        StartPosition = FormStartPosition.CenterScreen;
        MaximizeBox = false;
        MinimizeBox = false;
        Padding = new Padding(16);
    }

    protected string T(string english, string russian) => settings.T(english, russian);

    protected static Label Caption(string text) => new() { Text = text, AutoSize = true, Margin = new Padding(3, 6, 3, 6) };

    protected static Button Button(string text, EventHandler action)
    {
        var button = new Button { Text = text, AutoSize = true, MinimumSize = new Size(88, 30), UseVisualStyleBackColor = true };
        button.Click += action;
        return button;
    }

    protected static FlowLayoutPanel Column() => new()
    {
        Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, WrapContents = false, AutoScroll = true
    };

    protected static FlowLayoutPanel Footer() => new()
    {
        Dock = DockStyle.Bottom, Height = 40, FlowDirection = FlowDirection.RightToLeft, WrapContents = false
    };

    protected static ComboBox Picker(string[] options, int selected)
    {
        var combo = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 255 };
        combo.Items.AddRange(options);
        combo.SelectedIndex = selected;
        return combo;
    }

    protected static CheckBox Check(string text, bool selected) => new()
    {
        Text = text, Checked = selected, AutoSize = true, Margin = new Padding(3, 6, 3, 6)
    };

    protected ComboBox CloseModePicker(CloseMode selected)
    {
        var picker = Picker([T("Emergency", "Экстренное"), T("Safe", "Безопасное")], (int)selected);
        picker.AccessibleName = T("Closing mode", "Режим закрытия");
        return picker;
    }

    protected string CloseModeHelp() => T(
        "Emergency closing ends connections sooner but can discard unsaved changes. Safe closing lets the app save changes, but it may wait for input or stay open.",
        "Экстренное быстрее разрывает соединения, но может потерять несохранённые данные. Безопасное даёт приложению сохранить изменения, но оно может ждать ответа или остаться открытым.");

    protected Label CloseModeDescription()
    {
        var label = Caption(CloseModeHelp());
        label.MaximumSize = new Size(410, 0);
        label.ForeColor = SystemColors.GrayText;
        return label;
    }

    protected string[] DetailOptions() =>
        [T("IP address", "IP-адрес"), T("Country", "Страна"), T("IP address and country", "IP-адрес и страна")];
}

internal sealed class WelcomeWindow : ShieldWindow
{
    private readonly Preferences draft;
    private int step = 1;
    internal (string, bool, NotificationDetails, bool, CloseMode) Choice =>
        (draft.Language, draft.Notify, draft.Details, draft.ForceClose, draft.ClosingMode);

    internal WelcomeWindow(Preferences settings, Icon artwork) : base(new Preferences
    {
        Language = settings.Language, Notify = settings.Notify, Details = settings.Details,
        ForceClose = settings.ForceClose, ClosingMode = settings.ClosingMode
    }, artwork)
    {
        draft = base.settings;
        ClientSize = new Size(495, 380);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        Render();
    }

    private void Render()
    {
        SuspendLayout();
        AcceptButton = null;
        ActiveControl = null;
        foreach (Control child in Controls.Cast<Control>().ToArray()) child.Dispose();
        Text = T("Welcome to Route Shield", "Добро пожаловать в Route Shield");
        var body = Column();
        body.Controls.Add(Caption(T($"Step {step} of 3", $"Шаг {step} из 3")));
        string title, description;
        switch (step)
        {
            case 1:
                title = T("Check your connection", "Проверьте своё соединение");
                description = T("Route Shield shows your public IP addresses and their countries before you open an app. Choose the interface language to get started.",
                    "Route Shield показывает внешние IP-адреса и их страны перед запуском приложения. Выберите язык интерфейса.");
                break;
            case 2:
                title = T("IP change notifications", "Уведомления о смене IP");
                description = T("Get notified when your public address changes, for example when a VPN connects or disconnects.",
                    "Получайте уведомление, когда внешний адрес меняется, например при подключении или отключении VPN.");
                break;
            default:
                title = T("Close tracked apps", "Завершение приложений из списка");
                description = T("Route Shield can close tracked apps on a confirmed IP change, for example when a VPN connects or disconnects.",
                    "Route Shield может закрыть приложения из списка при смене внешнего IP, например после подключения или отключения VPN.");
                break;
        }
        var heading = Caption(title);
        heading.Font = new Font(Font.FontFamily, 16, FontStyle.Bold);
        body.Controls.Add(heading);
        var explanation = Caption(description);
        explanation.MaximumSize = new Size(425, 0);
        body.Controls.Add(explanation);
        if (step == 1)
        {
            body.Controls.Add(Caption(T("Interface language", "Язык интерфейса")));
            var language = Picker(["English", "Русский"], draft.Language == "ru" ? 1 : 0);
            language.SelectedIndexChanged += (_, _) =>
            {
                draft.Language = language.SelectedIndex == 1 ? "ru" : "en";
                BeginInvoke(Render);
            };
            body.Controls.Add(language);
        }
        else if (step == 2)
        {
            var notify = Check(T("Notify when the IP changes", "Уведомлять о смене IP"), draft.Notify);
            var details = Picker(DetailOptions(), (int)draft.Details);
            details.Enabled = draft.Notify;
            notify.CheckedChanged += (_, _) => details.Enabled = draft.Notify = notify.Checked;
            details.SelectedIndexChanged += (_, _) => draft.Details = (NotificationDetails)details.SelectedIndex;
            body.Controls.Add(notify);
            body.Controls.Add(Caption(T("Notification details", "Содержимое уведомлений")));
            body.Controls.Add(details);
        }
        else
        {
            var close = Check(T("Close apps on IP changes", "Закрывать приложения при смене IP"), draft.ForceClose);
            close.CheckedChanged += (_, _) => draft.ForceClose = close.Checked;
            var mode = CloseModePicker(draft.ClosingMode);
            mode.SelectedIndexChanged += (_, _) => draft.ClosingMode = (CloseMode)mode.SelectedIndex;
            body.Controls.AddRange([close, Caption(T("Closing mode", "Режим закрытия")), mode, CloseModeDescription()]);
        }
        var footer = Footer();
        var next = Button(step == 3 ? T("Done", "Готово") : T("Continue", "Продолжить"), (_, _) =>
        {
            if (step == 3) { DialogResult = DialogResult.OK; return; }
            step++;
            Render();
        });
        footer.Controls.Add(next);
        if (step > 1) footer.Controls.Add(Button(T("Back", "Назад"), (_, _) => { step--; Render(); }));
        Controls.Add(body);
        Controls.Add(footer);
        AcceptButton = next;
        ResumeLayout();
    }
}

// Retain the native checkbox keyboard and accessibility behavior.
internal sealed class SettingsToggle : CheckBox
{
    internal SettingsToggle(string title, bool selected)
    {
        AccessibleName = title;
        Checked = selected;
        Size = new Size(36, 21);
        AutoSize = false;
        Margin = new Padding(6, 0, 0, 0);
    }

    protected override void OnPaint(PaintEventArgs paint)
    {
        if (SystemInformation.HighContrast) { base.OnPaint(paint); return; }
        paint.Graphics.Clear(BackColor);
        paint.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
        int inset = 2;
        int diameter = Height - inset * 2;
        var left = new Rectangle(inset, inset, diameter, diameter);
        var right = new Rectangle(Width - diameter - inset, inset, diameter, diameter);
        using var track = new GraphicsPath();
        track.AddArc(left, 90, 180);
        track.AddArc(right, 270, 180);
        track.CloseFigure();
        using var fill = new SolidBrush(Checked ? SystemColors.Highlight : Color.FromArgb(110, 117, 129));
        paint.Graphics.FillPath(fill, track);
        using var thumb = new SolidBrush(Enabled ? Color.White : Color.Gainsboro);
        paint.Graphics.FillEllipse(thumb, Rectangle.Inflate(Checked ? right : left, -2, -2));
        if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(paint.Graphics, ClientRectangle);
    }
}

internal sealed class SettingsWindow : ShieldWindow
{
    private readonly CheckBox four, six, country, notify, close, sleep, startup;
    private readonly ComboBox language, details, mode, sleepMode;
    private readonly Button updateButton;
    private readonly Label availableVersion;
    private readonly SettingsToggle mask;
    private readonly ToolTip helpTips = new() { AutoPopDelay = 20000, ShowAlways = true };
    private readonly Dictionary<Guid, AppClosingRule> ipRules;
    private readonly Dictionary<Guid, AppClosingRule> sleepRules;
    internal (Dictionary<Guid, AppClosingRule>, Dictionary<Guid, AppClosingRule>, bool) ExtraChoice =>
        (ipRules, sleepRules, mask.Checked);
    private readonly TabControl tabs = new() { Dock = DockStyle.Fill };

    internal void ShowUpdate(Release? release, bool focus = false)
    {
        updateButton.Text = release is null ? T("Check", "Проверить") : T("Install…", "Установить…");
        availableVersion.Text = release is null ? "" :
            T($"Version {release.DisplayVersion} is available", $"Доступна версия {release.DisplayVersion}");
        availableVersion.Visible = release is not null;
        helpTips.SetToolTip(updateButton, release is null ? null : T("Open the release page", "Открыть страницу релиза"));
        updateButton.UseVisualStyleBackColor = release is null;
        updateButton.BackColor = release is null ? SystemColors.Control : SystemColors.Highlight;
        updateButton.ForeColor = release is null ? SystemColors.ControlText : SystemColors.HighlightText;
        if (!focus) return;
        tabs.SelectedIndex = 0;
        ActiveControl = updateButton;
        updateButton.Focus();
    }

    internal bool Startup => startup.Checked;
    internal (string, bool, bool, bool, bool, NotificationDetails, bool, bool, CloseMode, CloseMode) Choice =>
        (language.SelectedIndex == 1 ? "ru" : "en", four.Checked, six.Checked, country.Checked,
         notify.Checked, (NotificationDetails)details.SelectedIndex, close.Checked, sleep.Checked, (CloseMode)mode.SelectedIndex, (CloseMode)sleepMode.SelectedIndex);

    internal SettingsWindow(Preferences settings, Icon artwork, Func<NotificationDetails, Task> test,
        Func<Task> update, Action<string> open, Action<string> error, Diagnostics? diagnostics = null) : base(settings, artwork)
    {
        Text = T("Route Shield Settings", "Настройки Route Shield");
        Disposed += (_, _) => helpTips.Dispose();
        ClientSize = new Size(595, 635);
        MinimumSize = new Size(505, 400);
        var general = AddTab(T("General", "Основные"));
        var notifications = AddTab(T("Notifications", "Уведомления"));
        var diagnosticsTab = AddTab(T("Diagnostics", "Диагностика"));
        var about = AddTab(T("About Us", "О нас"));
        ipRules = new(settings.IPClosingRules);
        sleepRules = new(settings.SleepClosingRules);

        updateButton = Button(T("Check", "Проверить"),
            async (sender, _) => await RunButton((Button)sender!, update));
        availableVersion = SecondaryLabel("");
        availableVersion.Name = "AvailableVersion";
        availableVersion.Visible = false;
        general.Controls.Add(Card(general, [Row(T("Check for updates", "Проверка обновлений"), updateButton,
            subtitles: [SecondaryLabel(T($"Version {Updates.Current}", $"Версия {Updates.Current}")), availableVersion])]));
        language = Picker(["English", "Русский"], settings.Language == "ru" ? 1 : 0);
        language.Width = 155;
        language.AccessibleName = T("Interface language", "Язык интерфейса");
        general.Controls.Add(Card(general, [Row(language.AccessibleName, language)]));
        startup = new SettingsToggle(T("Launch at sign-in", "Запускать при входе в Windows"), false);
        try { startup.Checked = WindowsApps.StartsAtLogin; }
        catch (Exception problem) when (TrayApplication.IsFileError(problem)) { startup.Enabled = false; }
        general.Controls.Add(Caption(T("Startup", "Автозапуск")));
        general.Controls.Add(Card(general, [Row(T("Launch at sign-in", "Запускать при входе в Windows"), startup)]));
        general.Controls.Add(Caption(T("Show connection details", "Показывать информацию о соединении")));
        four = new SettingsToggle("IPv4", settings.ShowIPv4);
        six = new SettingsToggle("IPv6", settings.ShowIPv6);
        country = new SettingsToggle(T("Connection country", "Страна соединения"), settings.ShowCountry);
        general.Controls.Add(Card(general, [
            Row("IPv4", four), Row("IPv6", six), Row(T("Connection country", "Страна соединения"), country)
        ]));
        close = new SettingsToggle(T("On IP change", "При смене IP"), settings.ForceClose);
        sleep = new SettingsToggle(T("On sleep", "При уходе в сон"), settings.CloseOnSleep);
        string[] modes = [T("Emergency", "Экстренное"), T("Safe", "Безопасное"),
            T("Per app", "Для каждого приложения")];
        mode = Picker(modes, (int)settings.ClosingMode);
        sleepMode = Picker(modes, (int)settings.SleepClosingMode);
        var closing = Caption(T("Closing apps", "Закрытие приложений"));
        closing.Font = new Font(Font, FontStyle.Bold);
        general.Controls.Add(WithHelp(closing, CloseModeHelp()));
        AddClosingCard(close, mode, ipRules);
        AddClosingCard(sleep, sleepMode, sleepRules, T(
            "Closing the lid triggers this setting when the computer goes to sleep. Apps may need more time than the system allows.",
            "При закрытии крышки настройка срабатывает, если компьютер уходит в сон. Приложение может не успеть закрыться до сна."));

        void AddClosingCard(CheckBox toggle, ComboBox picker, Dictionary<Guid, AppClosingRule> rules, string? help = null)
        {
            picker.Width = 175;
            picker.AccessibleName = toggle.AccessibleName;
            List<Control> rows = [Row(toggle.AccessibleName!, toggle, picker, help: help)];
            foreach (var app in settings.Apps)
            {
                var rule = rules.GetValueOrDefault(app.Id) ?? new();
                var enabled = new SettingsToggle(app.Name, rule.Enabled);
                var method = CloseModePicker(rule.Mode);
                method.AccessibleName += " · " + app.Name;
                method.Width = 135;
                void SaveRule() => rules[app.Id] = new(enabled.Checked, (CloseMode)method.SelectedIndex);
                enabled.CheckedChanged += (_, _) => SaveRule();
                method.SelectedIndexChanged += (_, _) => SaveRule();
                using var icon = WindowsApps.IconFor(app);
                var image = new PictureBox { Size = new Size(20, 20), SizeMode = PictureBoxSizeMode.Zoom,
                    Image = icon.ToBitmap(), Margin = new Padding(0, 0, 8, 0) };
                image.Disposed += (_, _) => image.Image?.Dispose();
                rows.Add(Row(app.Name, enabled, method, image));
            }
            if (rows.Count == 1) rows.Add(Row(T("No apps added", "Список приложений пуст")));
            var card = Card(general, rows);
            general.Controls.Add(card);
            picker.SelectedIndexChanged += (_, _) => UpdateRows();
            card.VisibleChanged += (_, _) => UpdateRows();
            void UpdateRows()
            {
                card.SuspendLayout();
                foreach (Control row in card.Controls.Cast<Control>().Skip(1))
                    row.Visible = picker.SelectedIndex == (int)CloseMode.Individual;
                card.ResumeLayout();
            }
            UpdateRows();
        }
        var config = Button(T("Open…", "Открыть…"), (_, _) =>
        {
            if (File.Exists(Preferences.FilePath)) open(Preferences.FilePath);
            else error(T("The settings file has not been saved yet.", "Файл настроек ещё не сохранён."));
        });
        general.Controls.Add(Card(general, [Row(T("Configuration file", "Конфигурационный файл"), config)]));

        var notifyTitle = T("Notify when the IP changes", "Уведомлять о смене IP");
        notify = new SettingsToggle(notifyTitle, settings.Notify);
        details = Picker(DetailOptions(), (int)settings.Details);
        var testButton = Button(T("Check", "Проверить"),
            async (sender, _) => await RunButton((Button)sender!, () => test((NotificationDetails)details.SelectedIndex)));
        void SetNotificationControls() => details.Enabled = testButton.Enabled = notify.Checked;
        notify.CheckedChanged += (_, _) => SetNotificationControls();
        SetNotificationControls();
        details.Width = 158;
        details.AccessibleName = T("Notification details", "Содержимое уведомления");
        var notificationSettings = Button(T("Open…", "Открыть…"), (_, _) => open("ms-settings:notifications"));
        notifications.Controls.Add(Card(notifications, [
            Row(notifyTitle, notify),
            Row(details.AccessibleName, details),
            Row(T("Test notification", "Проверка уведомлений"), testButton),
            Row(T("Windows notification settings", "Параметры уведомлений Windows"), notificationSettings)
        ]));

        var maskTitle = T("Hide IP addresses on screen", "Скрывать IP-адреса на экране");
        mask = new SettingsToggle(maskTitle, settings.MaskAddresses);
        var journal = new TextBox
        {
            Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, Height = 248,
            Dock = DockStyle.Fill, BorderStyle = BorderStyle.None, BackColor = CardColor,
            MinimumSize = new Size(0, 248),
            Margin = new Padding(12, 8, 12, 12)
        };
        var journalHelp = T("Last 150 entries from this session. The log omits IP addresses and file paths.",
            "Последние 150 записей за этот запуск. IP-адреса и пути к файлам в журнал не записываются.");
        var maskHelp = T("Hides addresses in the menu and the prelaunch check. IP change notifications use their own settings.",
            "Скрывает адреса в меню и окне проверки перед запуском. Уведомления о смене IP используют свои настройки.");
        var copy = Button(T("Copy", "Копировать"), (_, _) =>
        {
            if (diagnostics?.Text is { Length: > 0 } text) Clipboard.SetText(text);
        });
        diagnosticsTab.Controls.AddRange([
            Card(diagnosticsTab, [Row(maskTitle, mask, help: maskHelp)]),
            Card(diagnosticsTab, [Row(T("Event log", "Журнал событий"), help: journalHelp), journal]),
            Card(diagnosticsTab, [Row(T("Copy diagnostics", "Скопировать диагностику"), copy)])
        ]);
        void RefreshJournal()
        {
            if (diagnosticsTab.Visible)
            {
                journal.Text = diagnostics?.Text ?? "";
                journal.SelectionStart = journal.TextLength;
                journal.ScrollToCaret();
            }
        }
        diagnosticsTab.VisibleChanged += (_, _) => RefreshJournal();
        if (diagnostics is not null)
        {
            diagnostics.Changed += RefreshJournal;
            Disposed += (_, _) => diagnostics.Changed -= RefreshJournal;
        }

        var repository = Button(T("Open…", "Открыть…"), (_, _) => open(Program.Repo));
        about.Controls.Add(Card(about, [
            Row("Route Shield", subtitles: [SecondaryLabel(T($"Version {Updates.Current}", $"Версия {Updates.Current}"))]),
            Row(T("GitHub repository", "Репозиторий на GitHub"), repository)
        ]));

        var footer = Footer();
        var save = Button(T("Save", "Сохранить"), (_, _) =>
        {
            bool enablingEmergency = HasNewEmergencyRule(close.Checked, mode, ipRules, true) ||
                HasNewEmergencyRule(sleep.Checked, sleepMode, sleepRules, false);
            if (!enablingEmergency || MessageBox.Show(this,
                T("Tracked apps may lose unsaved changes. Enable force-quit?", "Несохранённые данные могут потеряться. Включить принудительное завершение?"),
                "Route Shield", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) == DialogResult.Yes)
                DialogResult = DialogResult.OK;
        });
        bool HasNewEmergencyRule(bool enabled, ComboBox picker, Dictionary<Guid, AppClosingRule> rules, bool ipChange)
        {
            if (!enabled) return false;
            var previous = settings.ActiveClosingRules(ipChange);
            return settings.Apps.Any(app =>
                (picker.SelectedIndex == (int)CloseMode.Emergency ||
                    picker.SelectedIndex == (int)CloseMode.Individual &&
                    rules.GetValueOrDefault(app.Id) is { Enabled: true, Mode: CloseMode.Emergency }) &&
                (!previous.TryGetValue(app.Id, out var before) || before != CloseMode.Emergency));
        }
        var cancel = Button(T("Cancel", "Отмена"), (_, _) => DialogResult = DialogResult.Cancel);
        footer.Controls.AddRange([save, cancel]);
        Controls.Add(tabs);
        Controls.Add(footer);
        AcceptButton = save;
        CancelButton = cancel;

        FlowLayoutPanel AddTab(string title)
        {
            var page = new TabPage(title) { Padding = new Padding(10), BackColor = BackColor };
            var column = Column();
            page.Controls.Add(column);
            tabs.TabPages.Add(page);
            return column;
        }
    }

    private static Color CardColor => SystemInformation.HighContrast ? SystemColors.Window : Color.FromArgb(234, 237, 242);

    private static Label SecondaryLabel(string text) => new()
    {
        Text = text, AutoSize = true, ForeColor = SystemColors.GrayText,
        Margin = new Padding(0, 3, 0, 0)
    };

    private Control Card(FlowLayoutPanel parent, List<Control> rows)
    {
        var card = new TableLayoutPanel
        {
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ColumnCount = 1,
            Width = 425, Padding = new Padding(1), CellBorderStyle = TableLayoutPanelCellBorderStyle.Single,
            BackColor = SystemInformation.HighContrast ? SystemColors.Window : Color.FromArgb(219, 224, 231)
        };
        card.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        foreach (var row in rows) card.Controls.Add(row, 0, card.RowCount++);
        void SizeCard()
        {
            // Reserve the same gutter on every tab, even without a vertical scroll bar.
            if (card.IsDisposed) return;
            int tabPadding = parent.Parent?.Padding.Horizontal ?? 0;
            int width = Math.Max(0, tabs.DisplayRectangle.Width - tabPadding -
                SystemInformation.VerticalScrollBarWidth - card.Margin.Horizontal - 2);
            if (width == 0) return;
            card.MinimumSize = card.MaximumSize = new Size(width, 0);
            card.Width = width;
        }
        tabs.SizeChanged += (_, _) => SizeCard();
        card.SizeChanged += (_, _) =>
        {
            if (card.Width < 20 || card.Height < 20 || SystemInformation.HighContrast) return;
            using var shape = new GraphicsPath();
            const int diameter = 20;
            shape.AddArc(0, 0, diameter, diameter, 180, 90);
            shape.AddArc(card.Width - diameter, 0, diameter, diameter, 270, 90);
            shape.AddArc(card.Width - diameter, card.Height - diameter, diameter, diameter, 0, 90);
            shape.AddArc(0, card.Height - diameter, diameter, diameter, 90, 90);
            shape.CloseFigure();
            card.Region = new Region(shape);
        };
        SizeCard();
        return card;
    }

    private Control WithHelp(Label label, string help)
    {
        var mark = new HelpMark
        {
            AccessibleName = help,
            AccessibleRole = AccessibleRole.Graphic,
            Margin = new Padding(3, 0, 0, 0),
            Anchor = AnchorStyles.Left
        };
        helpTips.SetToolTip(mark, help);
        var pair = new TableLayoutPanel
        {
            AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink, ColumnCount = 2,
            RowCount = 1, Margin = label.Margin, Anchor = AnchorStyles.Left
        };
        label.Margin = Padding.Empty;
        label.Anchor = AnchorStyles.Left;
        label.AutoSize = true;
        pair.Controls.Add(label, 0, 0);
        pair.Controls.Add(mark, 1, 0);
        return pair;
    }

    private sealed class HelpMark : Control
    {
        protected override Size DefaultSize => new(24, 24);

        protected override void OnPaint(PaintEventArgs paint)
        {
            paint.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
            int diameter = (int)Math.Round(14 * DeviceDpi / 96.0);
            var bounds = new Rectangle((Width - diameter) / 2, (Height - diameter) / 2, diameter, diameter);
            using var outline = new Pen(SystemColors.GrayText);
            paint.Graphics.DrawEllipse(outline, bounds);
            TextRenderer.DrawText(paint.Graphics, "!", SystemFonts.MenuFont ?? Font, ClientRectangle,
                SystemColors.GrayText, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter |
                TextFormatFlags.NoPadding);
        }
    }

    private Control Row(string title, Control? toggle = null, Control? picker = null, Control? icon = null,
        string? help = null, Label[]? subtitles = null)
    {
        Color background = CardColor;
        var row = new TableLayoutPanel { AutoSize = true, AutoSizeMode = AutoSizeMode.GrowAndShrink,
            Dock = DockStyle.Fill, Margin = Padding.Empty, Padding = new Padding(9, 6, 9, 6), BackColor = background,
            ColumnCount = 4, RowCount = 1 };
        row.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        row.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        row.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        row.ColumnStyles.Add(new ColumnStyle(SizeType.AutoSize));
        if (icon is not null) { icon.Anchor = AnchorStyles.Left; row.Controls.Add(icon, 0, 0); }
        var label = new Label { Text = title, AutoEllipsis = true, Dock = DockStyle.Fill, TextAlign = ContentAlignment.MiddleLeft,
            MinimumSize = new Size(28, 26) };
        Control heading = help is null ? label : WithHelp(label, help);
        if (subtitles is not null)
        {
            var text = new FlowLayoutPanel
            {
                AutoSize = true, FlowDirection = FlowDirection.TopDown, WrapContents = false,
                Margin = Padding.Empty, Anchor = AnchorStyles.Left
            };
            label.AutoSize = true;
            label.Dock = DockStyle.None;
            heading.Margin = Padding.Empty;
            text.Controls.Add(heading);
            text.Controls.AddRange(subtitles);
            heading = text;
        }
        row.Controls.Add(heading, 1, 0);
        if (picker is not null) { picker.Anchor = AnchorStyles.Right; row.Controls.Add(picker, 2, 0); }
        if (toggle is not null) { toggle.Anchor = AnchorStyles.Right; toggle.BackColor = background; row.Controls.Add(toggle, 3, 0); }
        return row;
    }

    private static async Task RunButton(Button button, Func<Task> action)
    {
        button.Enabled = false;
        try { await action(); }
        finally { if (!button.IsDisposed) button.Enabled = true; }
    }
}

internal sealed class ReleaseNotesWindow : ShieldWindow
{
    internal ReleaseNotesWindow(Preferences settings, Icon artwork, string notes) : base(settings, artwork)
    {
        Text = T($"What’s New in Route Shield {Updates.Current}", $"Что нового в Route Shield {Updates.Current}");
        ClientSize = new Size(570, 390);
        MinimumSize = new Size(420, 315);
        var body = new TextBox
        {
            Dock = DockStyle.Fill, Multiline = true, ReadOnly = true, Text = notes,
            ScrollBars = ScrollBars.Vertical, BackColor = BackColor
        };
        var footer = Footer();
        var done = Button("OK", (_, _) => Close());
        footer.Controls.Add(done);
        Controls.Add(body);
        Controls.Add(footer);
        AcceptButton = done;
        CancelButton = done;
        ActiveControl = done;
    }
}

internal sealed class AppsWindow : ShieldWindow
{
    private readonly FlowLayoutPanel grid = new()
    {
        Dock = DockStyle.Fill, AutoScroll = true, WrapContents = true, Padding = new Padding(2),
        BorderStyle = BorderStyle.FixedSingle
    };
    private readonly Func<List<TrackedApp>, bool> save;
    private readonly Action<string> error;

    internal AppsWindow(Preferences settings, Icon artwork, Func<List<TrackedApp>, bool> save, Action<string> error)
        : base(settings, artwork)
    {
        this.save = save;
        this.error = error;
        Text = T("Add Apps", "Добавить приложения");
        ClientSize = new Size(545, 380);
        MinimumSize = new Size(365, 260);
        MaximizeBox = true;
        var header = new FlowLayoutPanel { Dock = DockStyle.Top, Height = 55, WrapContents = false };
        var instructions = Caption(T("Drag .exe files or shortcuts here.\nYou can select several in File Explorer.",
            "Перетащите сюда .exe или ярлыки.\nВ Проводнике можно выбрать несколько."));
        header.Controls.Add(instructions);
        var footer = Footer();
        footer.Controls.Add(Button(T("Choose App…", "Выбрать приложение…"), (_, _) => Browse()));
        Controls.Add(grid);
        Controls.Add(header);
        Controls.Add(footer);
        WireDrop(this);
        WireDrop(grid);
        WireDrop(header);
        WireDrop(instructions);
        Render();
    }

    private void Browse()
    {
        using var picker = new OpenFileDialog
        {
            Multiselect = true, DereferenceLinks = false,
            Title = T("Choose App", "Выбрать приложение"),
            Filter = T("Applications (*.exe)|*.exe", "Приложения (*.exe)|*.exe"),
            CheckFileExists = true
        };
        if (picker.ShowDialog(this) == DialogResult.OK) AddFiles(picker.FileNames, executableOnly: true);
    }

    private void WireDrop(Control target)
    {
        target.AllowDrop = true;
        target.DragEnter += (_, args) => args.Effect = args.Data?.GetDataPresent(DataFormats.FileDrop) == true
            ? DragDropEffects.Copy : DragDropEffects.None;
        target.DragDrop += (_, args) =>
        {
            if (args.Data?.GetData(DataFormats.FileDrop) is string[] files) AddFiles(files);
        };
    }

    private void AddFiles(string[] files, bool executableOnly = false)
    {
        List<TrackedApp> next = [.. settings.Apps];
        List<string> rejected = [];
        foreach (string file in files)
        {
            if (executableOnly && !Path.GetExtension(file).Equals(".exe", StringComparison.OrdinalIgnoreCase))
            {
                rejected.Add(Path.GetFileName(file));
                continue;
            }
            try
            {
                var entry = WindowsApps.Read(file);
                if (!next.Any(app => string.Equals(app.Path, entry.Path, StringComparison.OrdinalIgnoreCase))) next.Add(entry);
            }
            catch (Exception problem) when (TrayApplication.IsFileError(problem)) { rejected.Add(Path.GetFileName(file)); }
        }
        if (next.Count > settings.Apps.Count && save(next)) Render();
        if (rejected.Count > 0) error(T("Could not add:", "Не удалось добавить:") + "\n" + string.Join("\n", rejected));
    }

    private void Render()
    {
        grid.SuspendLayout();
        foreach (Control child in grid.Controls.Cast<Control>().ToArray()) child.Dispose();
        foreach (var app in settings.Apps)
        {
            var tile = new Panel { Width = 108, Height = 125, Margin = new Padding(5) };
            var frame = new Panel { Location = new Point(11, 2), Size = new Size(86, 86) };
            frame.Paint += (_, args) =>
            {
                args.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                int radius = Math.Max(1, frame.ClientSize.Width * 9 / 86);
                using var outline = new GraphicsPath();
                outline.AddRoundedRectangle(new Rectangle(1, 1, frame.ClientSize.Width - 3, frame.ClientSize.Height - 3),
                    new Size(radius * 2, radius * 2));
                using var border = new Pen(SystemInformation.HighContrast ? SystemColors.WindowText : Color.FromArgb(214, 220, 227));
                args.Graphics.DrawPath(border, outline);
            };
            using var appIcon = WindowsApps.IconFor(app);
            var image = new PictureBox
            {
                Location = new Point(18, 22), Size = new Size(50, 50), Image = appIcon.ToBitmap(),
                SizeMode = PictureBoxSizeMode.Zoom
            };
            image.Disposed += (_, _) => image.Image?.Dispose();
            var name = new Label
            {
                Text = app.Name, Location = new Point(0, 94), Size = new Size(108, 30),
                TextAlign = ContentAlignment.TopCenter, AutoEllipsis = true
            };
            var remove = new Button
            {
                ForeColor = Color.White, BackColor = Color.FromArgb(177, 32, 50), FlatStyle = FlatStyle.Flat,
                Size = new Size(23, 23), Location = new Point(56, 7), TabStop = true,
                AccessibleName = T($"Remove {app.Name}", $"Удалить {app.Name}")
            };
            remove.FlatAppearance.BorderSize = 0;
            remove.Paint += (_, args) =>
            {
                var bounds = remove.ClientRectangle;
                float centerX = (bounds.Width - 1) / 2f;
                float centerY = (bounds.Height - 1) / 2f;
                float halfLength = bounds.Width * 3.5f / 23f;
                args.Graphics.SmoothingMode = SmoothingMode.AntiAlias;
                using var stroke = new Pen(remove.ForeColor, bounds.Width * 1.5f / 23f)
                {
                    StartCap = LineCap.Round, EndCap = LineCap.Round
                };
                args.Graphics.DrawLine(stroke, centerX - halfLength, centerY - halfLength, centerX + halfLength, centerY + halfLength);
                args.Graphics.DrawLine(stroke, centerX + halfLength, centerY - halfLength, centerX - halfLength, centerY + halfLength);
            };
            void ShapeRemoveButton()
            {
                using var shape = new GraphicsPath();
                int diameter = Math.Max(2, remove.ClientSize.Width * 10 / 23);
                shape.AddRoundedRectangle(remove.ClientRectangle, new Size(diameter, diameter));
                var previous = remove.Region;
                remove.Region = new Region(shape);
                previous?.Dispose();
            }
            remove.SizeChanged += (_, _) => ShapeRemoveButton();
            ShapeRemoveButton();
            remove.Click += (_, _) =>
            {
                if (save(settings.Apps.Where(entry => entry.Id != app.Id).ToList())) Render();
            };
            frame.Controls.AddRange([image, remove]);
            remove.BringToFront();
            tile.Controls.AddRange([frame, name]);
            foreach (var control in new Control[] { tile, frame, image, name, remove }) WireDrop(control);
            grid.Controls.Add(tile);
        }
        grid.ResumeLayout();
    }
}

internal sealed class LaunchWindow : ShieldWindow
{
    internal LaunchWindow(Preferences settings, Icon artwork, TrackedApp[] apps, Connection connection,
        Func<Addresses, (string?, string?), string> format) : base(settings, artwork)
    {
        string title = apps.Length == 1 ? T($"Open {apps[0].Name}", $"Открыть {apps[0].Name}") :
            T($"Open apps ({apps.Length})", $"Открыть приложения ({apps.Length})");
        Text = title;
        ClientSize = new Size(630, apps.Length > 1 ? 365 : 315);
        FormBorderStyle = FormBorderStyle.FixedDialog;
        var content = new TableLayoutPanel { Dock = DockStyle.Fill, ColumnCount = 2, RowCount = 1 };
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Percent, 100));
        content.ColumnStyles.Add(new ColumnStyle(SizeType.Absolute, 124));
        var body = Column();
        var heading = Caption(title + "?");
        heading.Font = new Font(Font.FontFamily, 15, FontStyle.Bold);
        var names = Caption(string.Join(", ", apps.Select(app => app.Name)));
        names.Visible = apps.Length > 1;
        var guidance = Caption(T("Check the connection before opening.", "Проверьте соединение перед запуском."));
        var result = Caption(T("Checking public IP…", "Проверка внешнего IP…"));
        var detailsFont = new Font(Font, FontStyle.Bold);
        guidance.Font = result.Font = detailsFont;
        Disposed += (_, _) => detailsFont.Dispose();
        body.SizeChanged += (_, _) =>
        {
            var width = Math.Max(1, body.ClientSize.Width - SystemInformation.VerticalScrollBarWidth - 6);
            foreach (var label in new[] { heading, names, guidance, result }) label.MaximumSize = new Size(width, 0);
        };
        using var appIcon = apps.Length == 1 ? WindowsApps.IconFor(apps[0]) : (Icon)artwork.Clone();
        var image = new PictureBox
        {
            Image = appIcon.ToBitmap(), AccessibleName = string.Join(", ", apps.Select(app => app.Name)),
            SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(108, 108), Anchor = AnchorStyles.None
        };
        image.Disposed += (_, _) => image.Image?.Dispose();
        body.Controls.AddRange([heading, names, guidance, result]);
        content.Controls.Add(body, 0, 0);
        content.Controls.Add(image, 1, 0);
        var footer = Footer();
        var open = Button(T("Open", "Открыть"), (_, _) => DialogResult = DialogResult.OK);
        bool showConnection = settings.ShowIPv4 || settings.ShowIPv6 || settings.ShowCountry;
        guidance.Visible = result.Visible = showConnection;
        open.Enabled = !showConnection;
        var cancel = Button(T("Cancel", "Отмена"), (_, _) => DialogResult = DialogResult.Cancel);
        footer.Controls.AddRange([open, cancel]);
        Controls.Add(content);
        Controls.Add(footer);
        AcceptButton = open;
        CancelButton = cancel;
        var source = new CancellationTokenSource();
        var token = source.Token;
        Disposed += (_, _) => { source.Cancel(); source.Dispose(); };
        Shown += async (_, _) =>
        {
            if (!showConnection) return;
            try
            {
                var samples = await connection.Read(token);
                token.ThrowIfCancellationRequested();
                result.Text = format(samples, default);
                open.Enabled = true;
                if (settings.ShowCountry)
                {
                    var countries = await connection.Countries(samples, token);
                    token.ThrowIfCancellationRequested();
                    result.Text = format(samples, countries);
                }
            }
            catch (OperationCanceledException) when (token.IsCancellationRequested) { }
        };
    }
}
