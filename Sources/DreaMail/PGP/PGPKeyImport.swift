import Foundation

// Settings → OpenPGP keys: what an import is, kept out of the view so it is
// compiled into the unit tests.

/// Which button started an import.
enum PGPKeyImportKind: Equatable {
    case publicKeys, secretKeys
}

/// The file panel of Settings → OpenPGP keys. What to import, and into
/// which account, is fixed when the panel opens and kept apart from
/// `isPresented`: SwiftUI sets that to false before it calls the panel's
/// completion, so a kind derived from it read as "public" there and a secret
/// key was imported as its public half only.
struct PGPImportPanel: Equatable {
    struct Request: Equatable {
        let kind: PGPKeyImportKind
        let accountId: String
    }

    var isPresented = false
    private(set) var request: Request?

    mutating func open(_ kind: PGPKeyImportKind, accountId: String) {
        request = Request(kind: kind, accountId: accountId)
        isPresented = true
    }
}
