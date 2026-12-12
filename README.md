<div align="center">
  <img src="assets/route-shield.png" width="88" height="88" alt="Иконка Route Shield">
  <h1>Route Shield</h1>
  <p>Показывает внешний IP, предупреждает о его смене и по настройке закрывает выбранные приложения.</p>
  <p><strong>Русский</strong> · <a href="README.en.md">English</a></p>
  <p><a href="https://github.com/01trisha/route-shield/releases/latest">Скачать для macOS</a> · <a href="https://github.com/01trisha/route-shield/releases/tag/windows-v2.1.1-beta.1">Windows (бета)</a> · <a href="#установка">Установка</a></p>
</div>

## Что умеет

- **Показывает соединение.** Внешние IPv4, IPv6 и страна для каждого адреса видны в строке меню macOS или в трее Windows. Там же показаны время смены IP и индикаторы запущенных приложений.
- **Проверяет IP перед запуском.** Откройте приложение через меню Route Shield или созданный им ярлык, чтобы сверить соединение.
- **Уведомляет о смене IP.** В уведомлении можно показать новый адрес, страну или оба значения.
- **Закрывает выбранные приложения.** Настройте реакцию на смену IP и уход в сон отдельно, в том числе для каждого приложения. Безопасное закрытие даёт приложению возможность сохранить данные, экстренное завершает процесс быстрее. Это работает и для приложений, запущенных напрямую.

## Как выглядит

<table>
  <tr>
    <th width="50%">Меню Route Shield</th>
    <th width="50%">Настройки</th>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/ru-menu.png" width="242" alt="Меню Route Shield с тестовыми IP-адресами и индикаторами запущенных приложений"></td>
    <td align="center"><img src="assets/screenshots/ru-settings.png" width="376" alt="Настройки 2.1.1 с карточками обновлений, языка, автозапуска и закрытия приложений"></td>
  </tr>
  <tr>
    <th>Добавление приложений</th>
    <th>Проверка перед запуском</th>
  </tr>
  <tr>
    <td align="center"><img src="assets/screenshots/ru-add-apps.png" width="376" alt="Добавление ChatGPT, Claude, Gemini и VS Code"></td>
    <td align="center"><img src="assets/screenshots/ru-before-opening.png" width="376" alt="Проверка страны и внешних адресов перед запуском Claude"></td>
  </tr>
</table>

На скриншотах Route Shield 2.1.1 для macOS с демонстрационными адресами и списком приложений.

## Как работает

1. Откройте Route Shield и добавьте приложения перетаскиванием или через выбор файлов. Для запуска с проверкой используйте меню Route Shield или его ярлыки в Dock либо на рабочем столе Windows.
2. Утилита проверяет публичные IPv4 и IPv6 при изменениях сети и периодически в фоне. Для этого она обращается к ipify и ifconfig.me, а страну определяет через Country.is.
3. После подтверждения смены IP Route Shield выполняет действия, включённые в настройках. Он может отправить уведомление и закрыть выбранные приложения.

При раздельной маршрутизации VPN Route Shield и выбранное приложение могут выходить в интернет через разные адреса.

## Установка

### macOS

1. Скачайте универсальный DMG из раздела **Assets** в [релизе для macOS](https://github.com/01trisha/route-shield/releases/latest).
2. Откройте образ и перетащите **Route Shield.app** в **Программы**. Если скачали ZIP, распакуйте его и переместите приложение туда вручную.
3. Запустите Route Shield из **Программ**. Иконка появится в строке меню.

> [!NOTE]
> Сборка не нотариально заверена Apple. Если macOS не может проверить разработчика, откройте **Системные настройки → Конфиденциальность и безопасность** после первой попытки запуска и нажмите **Всё равно открыть**, если этот пункт доступен. [Инструкция Apple](https://support.apple.com/en-us/102445#openanyway)

<details>
<summary>Установить macOS-версию из исходников</summary>

Понадобятся Git и Xcode Command Line Tools. Если инструменты ещё не установлены, запустите `xcode-select --install`.

```sh
git clone https://github.com/01trisha/route-shield.git
cd route-shield
./install.sh
```

</details>

### Windows

1. Скачайте установщик `*-Setup.exe` или ZIP из раздела **Assets** в [бета-релизе для Windows](https://github.com/01trisha/route-shield/releases/tag/windows-v2.1.1-beta.1).
2. Запустите установщик или распакуйте ZIP целиком и откройте `RouteShield.exe`. .NET уже входит в сборку. Иконка появится в области уведомлений рядом с часами.

## Поддерживаемые платформы

| Платформа | Статус |
| --- | --- |
| macOS 13 Ventura и новее, Apple Silicon и Intel | Стабильная |
| Windows 11 x64 | Бета |
