import ApplicationServices

enum FocusKind: Equatable {
    case unknown, secure, editing, content, finder, dialog
}

struct FocusState: Equatable {
    var pid: pid_t = 0
    var bundle: String = ""
    var kind: FocusKind = .unknown
    var singleSelection = false
    var hasSelection = false

    var isFinder: Bool { bundle == "com.apple.finder" }
}

// Only structural metadata crosses the AX boundary. Never retain the focused
// element, text, selection contents, window title or the names of Finder items.
struct FocusNode {
    let role: String
    var subrole = ""
    var selectionCount: Int?
    var canEditText = false
    var columnCount: Int?
    var hasHeader = false

    var secure: Bool {
        role == kAXSecureTextFieldSubrole || subrole == kAXSecureTextFieldSubrole
    }

    var dialog: Bool {
        role == kAXSheetRole || role == kAXDialogSubrole ||
        [kAXDialogSubrole, kAXSystemDialogSubrole, "AXApplicationDialog",
         "AXApplicationAlertDialog"].contains(subrole)
    }

    var editing: Bool {
        canEditText || [kAXTextFieldRole, "AXTextArea", kAXComboBoxRole,
                        kAXSearchFieldSubrole].contains(role) ||
        subrole == kAXSearchFieldSubrole
    }

    var fileContainer: Bool {
        [kAXTableRole, kAXOutlineRole, kAXListRole, kAXGridRole,
         kAXBrowserRole].contains(role) || subrole == kAXContentListSubrole
    }
}

struct FocusSnapshot {
    var window: FocusNode?
    var modal = false
    // Leaf first. Finder needs the ancestors to disambiguate the file view
    // from a sidebar, a search field, and a file currently being renamed.
    var path: [FocusNode] = []

    func state(pid: pid_t, bundle: String) -> FocusState {
        var state = FocusState(pid: pid, bundle: bundle)
        if path.contains(where: { $0.secure }) {
            state.kind = .secure
        } else if modal || window?.dialog == true || path.contains(where: { $0.dialog }) {
            state.kind = .dialog
        } else if path.contains(where: { $0.editing }) {
            state.kind = .editing
        } else if state.isFinder, window == nil, path.first?.role == kAXApplicationRole {
            state.kind = .content
        } else if let leaf = path.first {
            let ignored = ["", kAXUnknownRole, kAXApplicationRole, kAXMenuRole,
                           kAXMenuItemRole, kAXMenuBarRole, kAXMenuBarItemRole]
            guard !ignored.contains(leaf.role) else { return state }
            state.kind = .content
            if state.isFinder, window?.role == kAXWindowRole, let count = fileSelectionCount {
                state.kind = .finder
                state.hasSelection = count > 0
                state.singleSelection = count == 1
            }
        }
        return state
    }

    private var fileSelectionCount: Int? {
        let excluded = [kAXToolbarRole, kAXButtonRole, kAXMenuButtonRole,
                        kAXMenuRole, kAXMenuItemRole, "AXSourceList", "AXSidebar"]
        guard !path.contains(where: {
            excluded.contains($0.role) || excluded.contains($0.subrole)
        }), let view = path.first(where: { $0.fileContainer && $0.selectionCount != nil })
        else { return nil }
        // Finder can expose both its sidebar and its file list as a plain
        // AXOutline. File lists support sortable column headers and/or
        // multiple columns. A single, headerless outline is ambiguous.
        if view.role == kAXOutlineRole,
           !path.contains(where: { $0.subrole == kAXContentListSubrole }) {
            guard path.contains(where: { $0.role == kAXScrollAreaRole }),
                  path.contains(where: { $0.role == kAXSplitGroupRole }),
                  (view.columnCount ?? 0) > 1 || view.hasHeader else { return nil }
        }
        return view.selectionCount
    }
}
