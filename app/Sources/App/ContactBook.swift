// The names in the Mac's contacts, read through the Contacts framework once macOS has asked the person: given name, family
// name and nickname, no other field. Nothing is written to the contacts.
import Contacts
import Foundation

final class ContactBook: NameBook {
    private lazy var store = CNContactStore()
    private var watcher: NSObjectProtocol?
    static let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey]

    var access: ContactNames.Access {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: return .notAsked
        case .authorized: return .allowed
        case .denied: return .notAllowed
        default: return .restricted
        }
    }

    func ask(_ answered: @escaping (Bool) -> Void) {
        store.requestAccess(for: .contacts) { allowed, _ in answered(allowed) }
    }

    func read() -> [ContactNames.Entry]? {
        let request = CNContactFetchRequest(keysToFetch: Self.keys.map { $0 as CNKeyDescriptor })
        var out: [ContactNames.Entry] = []
        do {
            try store.enumerateContacts(with: request) { c, _ in
                out.append(.init(given: c.givenName, family: c.familyName, nickname: c.nickname))
            }
        } catch {
            return nil
        }
        return out
    }

    func watch(_ changed: @escaping () -> Void) {
        _ = store
        watcher = NotificationCenter.default.addObserver(forName: .CNContactStoreDidChange, object: nil, queue: .main) { _ in changed() }
    }
}
