# awgvpn — установка и сопровождение сервера AmneziaWG

`./awgvpn` ставит сервер AmneziaWG в Docker и дальше его обслуживает:
добавляет и удаляет клиентов, пишет их профили и QR-коды. Если сеть научилась
блокировать сервер, `awgvpn` меняет параметры обфускации. Все настройки лежат
в одном файле, `vpn.env`.

AmneziaWG — это WireGuard с обфускацией, которую не распознаёт DPI.
`awgvpn` использует AmneziaWG 3.1: у каждого сервера свои случайные
параметры, заголовки сообщений зашифрованы, к пакетам добавляются случайные
хвосты.

Сервер может работать на одном хосте с OpenVPN в Docker и не трогать его.
Если заблокируют один протокол, у клиентов останется другой.

English version: [README.md](README.md).

## Чего он не делает

AmneziaWG работает только по UDP. Если сеть блокирует весь UDP-трафик или
IP-адрес сервера, AmneziaWG не поможет. Для этого нужен другой протокол,
например с маскировкой под TLS.

## Клиенты

Клиент должен поддерживать AmneziaWG 3.1. Официальные приложения WireGuard
подключиться не смогут: они не знают параметров обфускации. Приложение
AmneziaVPN с профилями AWG 3.1 не проверялось.

Проверены WG Tunnel 5.10.1 на Android и клиент на Windows. Варианты
для Linux ниже не проверялись.

### Пользователи и устройства

Ключ WireGuard работает на одном устройстве за раз: два устройства с одним
профилем выбивают друг друга. Поэтому у каждого пользователя на каждое
устройство из `DEVICES` (по умолчанию `android,windows,linux`) свой клиент:
свой ключ, адрес и профиль.

```
clients/
  alice/
    android.conf   android.png
    windows.conf   windows.png
    linux.conf     linux.png
  bob/
    ...
```

```bash
./awgvpn add bob carol      # пользователи bob и carol, все устройства из DEVICES
./awgvpn add bob/ipad       # ещё одно устройство для bob
./awgvpn qr bob/android     # QR-код в терминале
./awgvpn revoke bob/ipad    # одно устройство
./awgvpn revoke bob         # все устройства bob
```

Устройство, добавленное в `DEVICES`, следующий `up` выпустит всем
пользователям. Устройство, убранное из `DEVICES`, и пользователь, убранный из
`USERS`, продолжают работать, пока их не отзовут.

Клиенты, созданные до появления устройств (`clients/phone.conf`), продолжают
работать, `doctor` их перечисляет. Чтобы перенести такого клиента к
пользователю без нового ключа, выполните `./awgvpn mv phone alice/android` до
того, как менять `USERS`; порядок шагов описан в `CHANGELOG.md`.

Файл `.png` рядом с профилем — его QR-код. В профиле лежит закрытый ключ
устройства, поэтому отдавайте профиль только этому пользователю и только по
закрытому каналу.

### Android: WG Tunnel 5.10.1 и новее

Источники установки:

| Источник | Ссылка |
|---|---|
| Google Play | https://play.google.com/store/apps/details?id=com.zaneschepke.wireguardautotunnel |
| Собственный репозиторий F-Droid от WG Tunnel | https://fdroid.wgtunnel.com |
| IzzyOnDroid | https://apt.izzysoft.de/fdroid/index/apk/com.zaneschepke.wireguardautotunnel |
| GitHub, файл APK | https://github.com/wgtunnel/android/releases |

На GitHub для современного телефона берите `wgtunnel-standalone-v<version>-arm64.apk`,
для старого 32-битного — `-armv7.apk`. Файлы `fdroid` собраны для
репозитория F-Droid.

Чтобы импортировать профиль, нажмите `+` в WG Tunnel и отсканируйте QR-код
или импортируйте файл `.conf`.

### Windows: два клиента, подходит любой

| Клиент | Версия | Установка |
|---|---|---|
| WG Tunnel | 2.6.0 и новее | `winget install -e --id WGTunnel.WGTunnel` или `wgtunnel-<version>-win-x64-nsis.exe` с https://github.com/wgtunnel/desktop/releases |
| AmneziaWG for Windows | 3.1.0 и новее | `amneziawg-amd64-<version>.msi` с https://github.com/amnezia-vpn/amneziawg-windows-client/releases (там же сборки `arm64` и `x86`) |

WG Tunnel работает на Windows 10 версии 1803 и новее. Перед установкой
WG Tunnel 2.x удалите версию 1.x. В обоих клиентах импортируйте файл
`.conf`.

### Linux с рабочим столом: WG Tunnel

WG Tunnel 2.6.0 и новее поддерживает на Linux AmneziaWG до версии 3.1, на
x86_64 и ARM64. Пакеты лежат на https://github.com/wgtunnel/desktop/releases:
`.deb`, `.rpm`, `.pacman` и `.tar.gz`.

```bash
sudo apt install ./wgtunnel-2.6.0-linux-amd64.deb      # Debian, Ubuntu
sudo dnf copr enable zaneschepke/wgtunnel && sudo dnf install wgtunnel   # Fedora
yay -S wgtunnel-bin                                    # Arch (AUR)
```

Туннель работает как системная служба. Брандмауэр хоста должен быть
`nftables` или `iptables` с бэкендом nft. На Arch службу после установки
нужно запустить самому.

### WG Tunnel не подключается: выключите «Amnezia for all tunnels»

На любой платформе настройка **Settings → Advanced → Amnezia for all
tunnels** должна быть выключена. Когда она включена, WG Tunnel берёт значения
из неё, а не из профиля, и пустое поле там остаётся пустым для всех туннелей.
Тогда клиент отправляет обычный handshake WireGuard, сервер его отбрасывает,
и подключение не устанавливается. В `./awgvpn list` у этого устройства не
появляется новый handshake. Шифрование в обоих случаях одинаковое: настройка
меняет только обфускацию. Чтобы проверить, запустите туннель и откройте
**Live configuration**: там должны быть `Jc`, `S1` и `HeaderProtectionKey` из
профиля.

### Linux без рабочего стола: `awg-quick`

Клиент для командной строки — это модуль ядра AmneziaWG и `amneziawg-tools`
(`awg`, `awg-quick`). Оба нужны версии 3.1 или новее. Ставятся они из
репозиториев Amnezia, как описано в README модуля:
https://github.com/amnezia-vpn/amneziawg-linux-kernel-module#installation

```bash
# Ubuntu
sudo add-apt-repository ppa:amnezia/ppa && sudo apt install amneziawg
# Fedora
sudo dnf copr enable amneziavpn/amneziawg && sudo dnf install amneziawg-dkms amneziawg-tools

awg --version    # должно быть v3.1 или новее
```

Затем поднимите туннель из профиля:

```bash
sudo install -D -m 600 phone.conf /etc/amnezia/amneziawg/awg0.conf
sudo awg-quick up awg0
sudo awg show awg0      # строка "latest handshake" значит, что связь есть
sudo awg-quick down awg0
```

`awg-quick` называет интерфейс по имени файла, а имя интерфейса не длиннее
15 символов. Поэтому файл называется `awg0.conf`, как бы ни звали клиента.
Строке `DNS =` из профиля нужен `resolvconf`: без него `awg-quick up`
завершится ошибкой. Установите `openresolv` или удалите строку `DNS =`.

## Установка

Нужен Linux-хост с root. Если Docker нет, `./awgvpn install` поставит его
сам. Образ собирается из исходников на хосте. Сборку на хосте с 1 ГБ памяти
не проверяли.

```bash
cd awgvpn                                   # этот репозиторий
git archive HEAD | ssh root@<host> 'mkdir -p /opt/awgvpn && tar -x -C /opt/awgvpn'
ssh root@<host>
cd /opt/awgvpn
cp vpn.env.example vpn.env                  # необязательно: install создаст его сам
vi vpn.env                                  # USERS, DEVICES; VPN_PORT, если firewall требует фиксированный порт
./awgvpn install
./awgvpn doctor
./awgvpn qr <user>/android                  # QR-код для телефона
```

`install` заполняет то, что в `vpn.env` осталось пустым:

- `VPN_ENDPOINT` — публичный IPv4-адрес хоста;
- `VPN_PORT` — случайный свободный UDP-порт из диапазона 20000–60000. Это
  никогда не `51820` (стандартный порт WireGuard, его сканируют первым) и не
  порт OpenVPN;
- `VPN_SUBNET` — подсеть, которая не пересекается ни с маршрутами хоста, ни
  с подсетью OpenVPN.

После этого откройте `VPN_PORT` как UDP в облачном firewall (security group,
security list). На самом хосте правило обычно не нужно: трафик на
опубликованный порт Docker идёт через `FORWARD`, а не через `INPUT`. Другое
дело — хост со своим скриптом firewall: тогда до `install` задайте в
`VPN_PORT` порт, который этот скрипт пропускает.

`install` можно запускать повторно: ключи, параметры обфускации, порт,
подсеть и профили остаются прежними.

## Рядом с OpenVPN в Docker

На том же хосте может работать сервер OpenVPN в Docker, в контейнере с именем
на `openvpn`, например поставленный
[ovpn-installer](https://github.com/vadbosh/ovpn-installer). Тогда `awgvpn`
следит, чтобы `VPN_SUBNET` и `VPN_PORT` не совпали с его клиентской подсетью и
опубликованным портом. Клиентская подсеть есть только внутри контейнера,
поэтому `awgvpn` берёт её из переменной `VPN_SUBNET` контейнера, а если она не
задана — `10.20.0.0/24`.

Эту проверку выполняют `suggest`, `install` и `doctor`. `awgvpn` никогда не
останавливает, не перезапускает и не меняет этот контейнер, его образ и
файлы. `uninstall` удаляет только контейнер `amneziawg` и образы
`local/amneziawg`.

Другой VPN вне Docker или в контейнере с другим именем `awgvpn` не видит. Для
него задайте `VPN_SUBNET` и `VPN_PORT` вручную.

## Команды

| Команда | Что делает |
|---|---|
| `./awgvpn install` | ставит Docker, собирает образ, создаёт ключи сервера и параметры обфускации, запускает контейнер, выпускает каждому пользователю из `USERS` и `USERS_FILE` все устройства из `DEVICES` |
| `./awgvpn up` | применяет `vpn.env`. Изменения клиентов применяются сразу, без перезапуска. Изменение сервера пересоздаёт контейнер; если он не поднялся, возвращается прежний конфиг. После смены `VPN_SUBNET` новый адрес получает каждый клиент, чей адрес не входит в новую подсеть. Если профили надо переписать, `up` печатает команду `./awgvpn add …` |
| `./awgvpn add <user>[/<device>]…` | добавляет пользователя (все устройства из `DEVICES`) или одно устройство и пишет `clients/<user>/<device>.conf` и `.png`. Для существующего устройства переписывает профиль с теми же ключами. `--reissue` выпускает новые ключи: старый профиль сразу перестаёт работать. `--file <file>` читает имена пользователей по одному в строке |
| `./awgvpn qr <user>/<device>` | печатает профиль QR-кодом в терминале |
| `./awgvpn revoke <user>[/<device>]…` | удаляет одно устройство или все устройства пользователя вместе с ключами и профилями; они отключаются сразу |
| `./awgvpn mv <old> <user>/<device>` | переименовывает клиента, сохраняя ключ и адрес, поэтому уже импортированный на устройство профиль продолжает работать. Так же переносится клиент, созданный до появления устройств: `./awgvpn mv phone alice/android` |
| `./awgvpn list` | клиенты: адрес, последний handshake, трафик. «connected» — handshake за последние 180 секунд |
| `./awgvpn status` | контейнер, бэкенд, режим, адрес сервера, подсеть, версии, подключённые клиенты |
| `./awgvpn doctor` | проверки с вердиктом `ok`/`warn`/`fail` и командой, которая исправляет проблему |
| `./awgvpn suggest [--write]` | предлагает значения `vpn.env` для этого хоста; `--write` заполняет только пустые |
| `./awgvpn rotate` | новые параметры обфускации для сервера и всех профилей |
| `./awgvpn upgrade [<go-tag> <tools-tag>]` | без тегов показывает текущие и последние версии; с тегами собирает их и переключается. Если новые версии не поднялись, возвращаются старые |
| `./awgvpn down` | останавливает и удаляет контейнер. Ключи, профили и образ остаются; `./awgvpn up` запускает его снова. Голый `docker compose down` здесь падает с `required variable VPN_PORT is missing a value`: compose читает `.env`, а настройки лежат в `vpn.env` |
| `./awgvpn uninstall [--purge]` | удаляет контейнер и образ; `--purge` удаляет ещё `awg-data/` и `clients/` |

Подробно о команде: `./awgvpn <command> --help`.

## Когда делать rotate

`./awgvpn rotate` нужен, когда клиенты перестали подключаться, а `doctor` на
сервере проблем не находит: возможно, сеть научилась узнавать текущие
параметры. После `rotate` все клиенты перестают работать, пока не
импортируют новый профиль. Переходного периода нет: один сервер не принимает
два набора параметров.

## Профили

При подключении сервер ничего не передаёт клиенту: маршруты, DNS, адрес и
параметры обфускации записаны в профиле. Поэтому после смены `MODE`,
`VPN_ENDPOINT`, `VPN_PORT`, `VPN_DNS`, `VPN_ROUTES`, `VPN_SUBNET`, `VPN_MTU`
или `AWG_I1`–`AWG_I5` клиентам нужны новые профили. `up` печатает команду
ровно для тех клиентов, которых это касается.

В режиме `MODE=full` профиль отправляет в туннель и IPv6 (`::/0`), где он
отбрасывается. Иначе IPv6-трафик клиента пошёл бы мимо VPN.

## Режимы

| | `MODE=full` | `MODE=internal` |
|---|---|---|
| `AllowedIPs` в профиле | `0.0.0.0/0, ::/0` | `VPN_ROUTES` и `VPN_SUBNET` |
| `VPN_ROUTES` | пусто; если задан, `doctor` предупредит | обязателен |
| `VPN_DNS` | по умолчанию `1.1.1.1,8.8.8.8` | обязателен: DNS внутренней сети |

Каждый режим подробно — что идёт через туннель, что нужно от хоста,
установка и переключение, проверка: [doc/mode-full.RU.md](doc/mode-full.RU.md),
[doc/mode-internal.RU.md](doc/mode-internal.RU.md).

## Скорость

На сервере работает `amneziawg-go`, он шифрует в пространстве пользователя,
поэтому скорость упирается в CPU. На Oracle Cloud `VM.Standard.E2.1.Micro`
(1/8 OCPU) speedtest через туннель показал 56 Мбит/с на приём и 36 Мбит/с на
отдачу. Во время теста гипервизор забирал 40–60% процессорного времени
(`steal`). Для большей скорости нужен хост с полным ядром CPU.

## Что проверяет `doctor`

- Docker и Compose установлены, `vpn.env` проходит проверку, имена клиентов
  допустимые.
- Подсеть и порт соседа-OpenVPN не совпадают с `VPN_SUBNET` и `VPN_PORT`.
- Параметры обфускации в пределах AmneziaWG, и в каждом профиле общие
  значения те же, что на сервере.
- `awg-data/` и `clients/` читает только root.
- Контейнер работает и здоров, `VPN_PORT` опубликован.
- В `nat PREROUTING` есть переход `-j DOCKER`. Скрипт firewall на хосте может
  его удалить, и тогда клиенты теряют свой настоящий адрес.
- Хотя бы у одного клиента был handshake за последние 24 часа. Если ни у
  кого не было, сначала проверьте порт в облачном firewall.

Если хоть одна проверка не прошла, код выхода 1. Строки `hint:` после
проверок — это команды, их можно запускать как есть.

## Файлы

| Путь | Что хранит |
|---|---|
| `vpn.env` | настройки |
| `awg-data/server.key`, `server.pub` | ключи сервера |
| `awg-data/obfs.env` | параметры обфускации, включая `HeaderProtectionKey` |
| `awg-data/peers/<user>/` | ключи и адрес каждого устройства |
| `awg-data/awg0.conf` | конфиг сервера, собранный из файлов выше |
| `clients/<user>/<device>.conf`, `.png` | профиль одного устройства и его QR-код |

В `awg-data/` и `clients/` лежат приватные ключи. Не пересылайте профили
через мессенджеры и почту: профиля достаточно, чтобы пользоваться VPN. Чтобы
отключить утёкший профиль, выполните `./awgvpn add --reissue <user>/<device>`.

## Разработка

```bash
tests/run.sh                                    # юнит-тесты, Docker не нужен
shellcheck -x awgvpn lib/*.sh container/*.sh tests/*.sh
bash tests/it_image.sh                          # собирает образ, нужен Docker
```
