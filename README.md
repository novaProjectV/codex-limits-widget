# Codex Limits Widget

Небольшой виджет Windows для пятичасового и недельного лимитов OpenAI Codex. Показывает остаток, время до обновления лимита, тариф и доступные сбросы со сроками действия. Интерфейс на русском.

![Виджет с демонстрационными данными](docs/preview.png)

## Запуск

Нужны Windows 10 или 11, Windows PowerShell 5.1 и установленный Codex с сохранённым входом через ChatGPT. Подходит нативный Codex CLI в PATH или настольное приложение ChatGPT с Codex.

1. Скачайте [CodexLimitsWidget.exe](https://github.com/novaProjectV/codex-limits-widget/releases/latest/download/CodexLimitsWidget.exe).
2. Переместите файл в удобную папку и запустите его. Git и установка виджета не нужны.

EXE не подписан цифровой подписью, поэтому Windows может показать предупреждение при скачивании или запуске. SHA-256 указан в [релизе](https://github.com/novaProjectV/codex-limits-widget/releases/latest).

Основной профиль берётся из переменной окружения CODEX_HOME, если она задана. По умолчанию используется папка .codex в профиле пользователя Windows.

## Второй профиль

1. Войдите в Codex CLI под вторым аккаунтом с отдельной папкой CODEX_HOME. Если такой профиль уже есть, этот шаг можно пропустить. Пример для CMD:

   ~~~cmd
   set "CODEX_HOME=%LOCALAPPDATA%\CodexSecondProfile"
   codex login
   ~~~

2. В виджете откройте **⚙ → Второй профиль → Выбрать…** и укажите эту папку.
3. Кнопка **Открыть CLI** запустит Codex с выбранной папкой. Кнопка **Убрать** скрывает второй профиль из виджета. Файлы профиля при этом остаются на месте.

В настройках также доступны компактный режим, закрепление поверх окон и масштаб от 75% до 150%. Для автозапуска можно положить ярлык **CodexLimitsWidget.exe** в папку Windows **shell:startup**.

Виджет запрашивает данные через локальный Codex App Server раз в минуту. Кнопка ↻ обновляет их сразу. Параметры интерфейса и путь ко второму профилю хранятся на компьютере в **%LOCALAPPDATA%\CodexLimitsWidget\settings.json**. Вход и работа с токенами остаются на стороне Codex. Кнопок для использования сбросов в виджете нет.

Если Codex установлен вне PATH, путь можно указать явно из Windows PowerShell.

~~~powershell
.\CodexLimitsWidget.ps1 -CodexExe 'C:\path\to\codex.exe' -Launch
~~~

[Документация Codex App Server](https://learn.chatgpt.com/docs/app-server)

## Запуск и сборка из исходников

Из клонированного репозитория можно запустить **Start-Widget.cmd**. Чтобы собрать EXE, запустите в Windows PowerShell 5.1:

~~~powershell
.\Build-Release.ps1
~~~

Готовый файл появится в папке **dist**.

## English

A small Windows widget for OpenAI Codex usage limits. The UI is in Russian. Download [CodexLimitsWidget.exe](https://github.com/novaProjectV/codex-limits-widget/releases/latest/download/CodexLimitsWidget.exe) and run it with a signed-in Codex installation. In **⚙ → Второй профиль → Выбрать…**, select an optional second CODEX_HOME directory. **Открыть CLI** opens Codex with that profile. **Компактный режим** enables compact mode, **Поверх окон** pins the widget above other apps, and **Масштаб** sets its scale.
