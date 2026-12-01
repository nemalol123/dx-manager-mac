import Foundation
import DXCore
import DXEngine

enum L10n {
    static var language: AppLanguage = .system
    static var russian: Bool {
        switch language {
        case .ru: return true
        case .en: return false
        case .system: return Locale.preferredLanguages.first?.hasPrefix("ru") ?? false
        }
    }
}
func tr(_ en: String, _ ru: String) -> String { L10n.russian ? ru : en }

extension PerformanceProfile {
    var localized: String {
        switch self {
        case .ultraLowLatency: return tr("Ultra Low Latency", "Минимальная задержка")
        case .balanced: return tr("Balanced", "Сбалансированный")
        case .retinaQuality: return tr("Retina Quality", "Качество Retina")
        case .ultraQuality: return tr("Maximum Quality", "Максимальное качество")
        case .adaptive: return tr("Adaptive Quality", "Адаптивный")
        case .custom: return tr("Custom", "Свой")
        }
    }
    var summary: String {
        switch self {
        case .ultraLowLatency: return tr("H.264, up to 120 fps, short queues. The most responsive.", "H.264, до 120 кадр/с, короткие очереди. Самый отзывчивый.")
        case .balanced: return tr("H.265 at 60 fps, sharp and quick.", "H.265, 60 кадр/с: чётко и быстро.")
        case .retinaQuality: return tr("Every Retina pixel of the window, 80 Mbps.", "Каждый пиксель Retina-окна, 80 Мбит/с.")
        case .ultraQuality: return tr("10-bit H.265, 150 Mbps, Lanczos scaling, vertical sync.", "10 бит, H.265, 150 Мбит/с, Lanczos, верт. синхронизация.")
        case .adaptive: return tr("Bit rate follows the link and the phone temperature.", "Битрейт следует за каналом и температурой телефона.")
        case .custom: return tr("Your own parameters.", "Ваши параметры.")
        }
    }
}

extension SessionState {
    var text: String {
        switch self {
        case .idle, .stopped: return tr("Not connected", "Не подключено")
        case .preparing(let m):
            switch m {
            case "Checking the phone": return tr(m, "Проверка телефона")
            case "Starting DeX": return tr(m, "Запуск DeX")
            case "Creating the overlay display": return tr(m, "Создание overlay-дисплея")
            default: return m
            }
        case .running: return tr("DeX is running", "DeX работает")
        case .paused(.phoneLocked): return tr("The phone is locked", "Телефон заблокирован")
        case .paused(.phoneAsleep): return tr("The phone is asleep", "Телефон спит")
        case .reconnecting(let n): return tr("Reconnecting (attempt \(n))", "Переподключение (попытка \(n))")
        case .failed(let m): return m
        }
    }
    var hint: String? {
        switch self {
        case .paused: return tr("Unlock it on the phone: the session resumes by itself.", "Разблокируйте его на телефоне: сеанс продолжится сам.")
        case .reconnecting: return tr("Check the cable or Wi-Fi.", "Проверьте кабель или Wi-Fi.")
        default: return nil
        }
    }
}
