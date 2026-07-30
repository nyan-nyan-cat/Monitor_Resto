#Requires -Version 5.1
<#
.SYNOPSIS
    Установка мониторинга (Grafana Alloy) на кассовый моноблок Windows.
.DESCRIPTION
    Скрипт скачивает Grafana Alloy, генерирует конфигурацию (метрики железа +
    два лога маркировки "Честный знак") и устанавливает Alloy как службу
    Windows, которая по Push-модели (Prometheus Remote Write + Loki Push API)
    отправляет данные на центральный сервер мониторинга.

    Никаких входящих портов на кассе открывать не нужно: весь трафик
    исходящий (касса -> сервер), поэтому кассы могут находиться за NAT.
.NOTES
    Запускать от имени администратора.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

function Write-Step  { param($msg) Write-Host "`n==> $msg" -ForegroundColor Cyan }
function Write-Ok     { param($msg) Write-Host "[OK] $msg" -ForegroundColor Green }
function Write-WarnMsg{ param($msg) Write-Host "[!] $msg" -ForegroundColor Yellow }
function Write-Err    { param($msg) Write-Host "[ОШИБКА] $msg" -ForegroundColor Red }

# --------------------------------------------------------------------------
# 0. Проверка прав администратора
# --------------------------------------------------------------------------
$currentPrincipal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $currentPrincipal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Err "Этот скрипт нужно запускать от имени администратора."
    Write-Host "Перезапустите PowerShell с правами администратора и попробуйте снова."
    Read-Host "Нажмите Enter для выхода"
    exit 1
}
Write-Ok "Права администратора подтверждены."

# --------------------------------------------------------------------------
# 1. Сбор параметров
# --------------------------------------------------------------------------
Write-Step "Настройка подключения к центральному серверу мониторинга"

$ServerAddress = Read-Host "Введите IP или домен центрального сервера (например 203.0.113.10)"
if ([string]::IsNullOrWhiteSpace($ServerAddress)) { Write-Err "IP/домен сервера обязателен."; exit 1 }

$CashUser = Read-Host "Имя пользователя Windows, под которым работает кассовый софт (например User)"
if ([string]::IsNullOrWhiteSpace($CashUser)) { Write-Err "Имя пользователя обязательно."; exit 1 }

$defaultCashboxName = $env:COMPUTERNAME
$CashboxName = Read-Host "Название/ID этой кассы для дашбордов [$defaultCashboxName]"
if ([string]::IsNullOrWhiteSpace($CashboxName)) { $CashboxName = $defaultCashboxName }

$PushUser = Read-Host "Логин для push-авторизации на сервере (выданный админом сервера)"
$PushPasswordSecure = Read-Host "Пароль для push-авторизации" -AsSecureString
$PushPassword = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
    [Runtime.InteropServices.Marshal]::SecureStringToBSTR($PushPasswordSecure)
)

$tlsAnswer = Read-Host "Сервер использует самоподписанный TLS-сертификат? (Да/Нет) [Да]"
$TlsSkipVerify = if ($tlsAnswer -match "^(n|н|no|нет)") { "false" } else { "true" }

# Профиль пользователя (в forward-slash формате - так надёжнее работает
# glob-паттерн в Alloy на Windows).
$cashUserProfile = "C:/Users/$CashUser"

$prometheusWriteUrl = "https://$ServerAddress/api/v1/write"
$lokiPushUrl         = "https://$ServerAddress/loki/api/v1/push"

# --------------------------------------------------------------------------
# 2. Проверка сетевой доступности сервера (только диагностика, порт не открываем -
#    трафик исходящий, входящие правила брандмауэра для Push-модели не нужны)
# --------------------------------------------------------------------------
Write-Step "Проверка исходящего подключения к $ServerAddress:443"
try {
    $test = Test-NetConnection -ComputerName $ServerAddress -Port 443 -WarningAction SilentlyContinue
    if ($test.TcpTestSucceeded) {
        Write-Ok "Порт 443 на сервере доступен."
    } else {
        Write-WarnMsg "Не удалось подключиться к $ServerAddress:443. Проверьте, что сервер запущен и корпоративный firewall/провайдер не блокирует исходящий HTTPS-трафик."
    }
} catch {
    Write-WarnMsg "Не удалось проверить соединение (Test-NetConnection недоступен). Продолжаем установку."
}
Write-Host "Примечание: для Push-модели входящие правила в брандмауэре Windows на кассе НЕ требуются - весь трафик исходящий (касса -> сервер)." -ForegroundColor DarkGray

# --------------------------------------------------------------------------
# 3. Подготовка директорий
# --------------------------------------------------------------------------
$WorkDir   = "C:\RestoMonitor"
$ConfigDir = "$WorkDir\config"
$ConfigPath = "$ConfigDir\config.alloy"
New-Item -ItemType Directory -Force -Path $WorkDir, $ConfigDir | Out-Null

# --------------------------------------------------------------------------
# 4. Скачивание установщика Grafana Alloy
# --------------------------------------------------------------------------
Write-Step "Скачивание Grafana Alloy"
$installerZipUrl = "https://github.com/grafana/alloy/releases/latest/download/alloy-installer-windows-amd64.exe.zip"
$installerZipPath = "$WorkDir\alloy-installer-windows-amd64.exe.zip"
$installerExePath = "$WorkDir\alloy-installer-windows-amd64.exe"

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    Invoke-WebRequest -Uri $installerZipUrl -OutFile $installerZipPath -UseBasicParsing
    Write-Ok "Установщик скачан: $installerZipPath"
} catch {
    Write-Err "Не удалось скачать Grafana Alloy. Проверьте доступ к github.com. $_"
    exit 1
}

Expand-Archive -Path $installerZipPath -DestinationPath $WorkDir -Force
if (-not (Test-Path $installerExePath)) {
    # На случай если внутри архива установщик лежит в подпапке
    $found = Get-ChildItem -Path $WorkDir -Filter "alloy-installer-windows-amd64.exe" -Recurse | Select-Object -First 1
    if ($found) { $installerExePath = $found.FullName }
}
if (-not (Test-Path $installerExePath)) {
    Write-Err "Не найден alloy-installer-windows-amd64.exe после распаковки архива."
    exit 1
}
Write-Ok "Установщик распакован: $installerExePath"

# --------------------------------------------------------------------------
# 5. Генерация config.alloy из шаблона
# --------------------------------------------------------------------------
Write-Step "Генерация конфигурации Alloy"

$configTemplate = @'
// =========================================================================
//  Grafana Alloy - конфигурация кассы (сгенерировано Install-Monitoring.ps1)
// =========================================================================

prometheus.exporter.windows "cashbox" {
  enabled_collectors = ["cpu", "cs", "logical_disk", "memory", "net", "os", "service", "system", "tcp"]
}

prometheus.scrape "cashbox_metrics" {
  targets         = prometheus.exporter.windows.cashbox.targets
  forward_to      = [prometheus.remote_write.central.receiver]
  scrape_interval = "30s"
}

prometheus.remote_write "central" {
  endpoint {
    url = "__PROMETHEUS_WRITE_URL__"

    basic_auth {
      username = "__PUSH_USERNAME__"
      password = "__PUSH_PASSWORD__"
    }

    tls_config {
      insecure_skip_verify = __TLS_SKIP_VERIFY__
    }
  }

  external_labels = {
    cashbox = "__CASHBOX_NAME__",
  }
}

local.file_match "onlinemarking_log" {
  path_targets = [{
    "__path__" = "__CASH_USER_PROFILE__/AppData/Roaming/CashServer/Logs/plugin-Resto.Front.Api.OnlineMarkingVerificationPlugin*.log",
    "job"      = "onlinemarking",
    "cashbox"  = "__CASHBOX_NAME__",
  }]
}

loki.source.file "onlinemarking" {
  targets    = local.file_match.onlinemarking_log.targets
  forward_to = [loki.write.central.receiver]
}

local.file_match "messages_log" {
  path_targets = [{
    "__path__" = "__CASH_USER_PROFILE__/AppData/Roaming/CashServer/Logs/Messages.log",
    "job"      = "messages",
    "cashbox"  = "__CASHBOX_NAME__",
  }]
}

loki.source.file "messages" {
  targets    = local.file_match.messages_log.targets
  forward_to = [loki.write.central.receiver]
}

loki.write "central" {
  endpoint {
    url = "__LOKI_PUSH_URL__"

    basic_auth {
      username = "__PUSH_USERNAME__"
      password = "__PUSH_PASSWORD__"
    }

    tls_config {
      insecure_skip_verify = __TLS_SKIP_VERIFY__
    }
  }
}
'@

# Используем литеральный .Replace(), а не regex -replace, чтобы спецсимволы
# в пароле (например "$") не интерпретировались как обратные ссылки регэкспа.
$config = $configTemplate.
    Replace('__PROMETHEUS_WRITE_URL__', $prometheusWriteUrl).
    Replace('__LOKI_PUSH_URL__', $lokiPushUrl).
    Replace('__PUSH_USERNAME__', $PushUser).
    Replace('__PUSH_PASSWORD__', $PushPassword).
    Replace('__TLS_SKIP_VERIFY__', $TlsSkipVerify).
    Replace('__CASHBOX_NAME__', $CashboxName).
    Replace('__CASH_USER_PROFILE__', $cashUserProfile)

Set-Content -Path $ConfigPath -Value $config -Encoding UTF8
Write-Ok "Конфигурация записана: $ConfigPath"

# --------------------------------------------------------------------------
# 6. Тихая установка Alloy как службы Windows
# --------------------------------------------------------------------------
Write-Step "Установка Grafana Alloy как службы Windows"
$installArgs = @(
    "/S"
    "/CONFIG=`"$ConfigPath`""
    "/FORCEREGISTRY=yes"
)
Write-Host "Запуск: $installerExePath $($installArgs -join ' ')" -ForegroundColor DarkGray
$proc = Start-Process -FilePath $installerExePath -ArgumentList $installArgs -Wait -PassThru
if ($proc.ExitCode -ne 0) {
    Write-Err "Установщик Alloy завершился с кодом $($proc.ExitCode)."
    exit 1
}
Write-Ok "Alloy установлен."

# --------------------------------------------------------------------------
# 7. Проверка службы
# --------------------------------------------------------------------------
Write-Step "Проверка службы Alloy"
Start-Sleep -Seconds 3
$service = Get-Service -Name "Alloy" -ErrorAction SilentlyContinue
if (-not $service) {
    $service = Get-Service | Where-Object { $_.Name -like "*alloy*" } | Select-Object -First 1
}

if ($service) {
    if ($service.Status -ne "Running") {
        try { Start-Service -Name $service.Name } catch { }
        Start-Sleep -Seconds 2
        $service.Refresh()
    }
    Write-Ok "Служба '$($service.Name)': статус = $($service.Status)"
} else {
    Write-WarnMsg "Служба Alloy не найдена. Проверьте установку вручную (services.msc)."
}

# --------------------------------------------------------------------------
# 8. Итог
# --------------------------------------------------------------------------
Write-Step "Готово"
Write-Host "Касса '$CashboxName' настроена на отправку:" -ForegroundColor Green
Write-Host "  Метрики -> $prometheusWriteUrl"
Write-Host "  Логи    -> $lokiPushUrl"
Write-Host "  Читаемые логи:"
Write-Host "    - $cashUserProfile/AppData/Roaming/CashServer/Logs/plugin-Resto.Front.Api.OnlineMarkingVerificationPlugin*.log"
Write-Host "    - $cashUserProfile/AppData/Roaming/CashServer/Logs/Messages.log"
Write-Host ""
Write-Host "Через 1-2 минуты касса должна появиться на дашборде Grafana ('Кассы онлайн')." -ForegroundColor DarkGray
Write-Host "Логи установки службы Alloy (если что-то не так): Get-EventLog -LogName Application -Source Alloy" -ForegroundColor DarkGray
Read-Host "`nНажмите Enter для выхода"
