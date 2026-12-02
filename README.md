# DX Manager для macOS

Нативное приложение (Swift, SwiftUI, Metal, VideoToolbox) для Samsung DeX на Mac. Развитие [DX Manager](https://github.com/yingjiahang/DX-Manager-OneUI9) v2.0.1 (MIT) и сервера [scrcpy](https://github.com/Genymobile/scrcpy) 5.0.1 (Apache-2.0).
Проверено на Samsung Galaxy S25 Ultra (SM-S938B), One UI 9 / Android 17, MacBook с Apple M3 Pro, USB.

- Настоящий оконный DeX на виртуальном дисплее Android 17: без служебного окна на экране телефона.
- Экран телефона выключен, DeX работает. PIN и экран блокировки никогда не обходятся.
- Аппаратное кодирование Qualcomm с низкой задержкой → VideoToolbox → Metal без копирований; Retina пиксель в пиксель, H.264 / H.265, 8 и 10 бит.
- Настоящая мышь без захвата курсора, физическая клавиатура (UHID), дробная прокрутка трекпада, буфер обмена, звук, файлы, снимки, запись.
- Автоматическое восстановление связи и настроек телефона, даже после аварийного завершения.

Установка: [docs/INSTALL.md](docs/INSTALL.md) · Архитектура: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) · Аудит: [docs/AUDIT.md](docs/AUDIT.md) · Измерения: [docs/BENCHMARKS.md](docs/BENCHMARKS.md) · Проверки владельца: [docs/HARDWARE_TESTS.md](docs/HARDWARE_TESTS.md) · Итоговый отчёт: [docs/REPORT.md](docs/REPORT.md) · Лицензии: [THIRD_PARTY.md](THIRD_PARTY.md)

```bash
scripts/build-server.sh   # сервер для телефона: Android SDK 36, JDK 17
swift test                # тесты без телефона
scripts/package.sh        # dist/DX Manager.app, DMG, SHA256SUMS.txt
swift run -c release dxbench --profile balanced --seconds 15   # измерения на подключённом телефоне
```

Продолжение работы на другом устройстве: [docs/CONTINUE.md](docs/CONTINUE.md).
