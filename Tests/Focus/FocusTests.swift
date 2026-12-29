import ApplicationServices

private struct FocusTestFailure: Error, CustomStringConvertible {
    let description: String
}

func runFocusTests() throws {
    let finder = "com.apple.finder"
    let window = FocusNode(role: kAXWindowRole, subrole: kAXStandardWindowSubrole)
    func check(_ path: [FocusNode], _ kind: FocusKind, in bundle: String = "org.example.editor",
               selection: Int = 0, inWindow: FocusNode? = nil, modal: Bool = false,
               desktop: Bool = false, line: Int = #line) throws {
        let snapshot = FocusSnapshot(window: desktop ? nil : (inWindow ?? window),
                                     modal: modal, path: path)
        let observed = snapshot.state(pid: 22, bundle: bundle)
        let expected = FocusState(pid: 22, bundle: bundle, kind: kind,
                                  singleSelection: selection == 1, hasSelection: selection > 0)
        if observed != expected {
            throw FocusTestFailure(description: "FocusTests.swift:\(line): \(observed) != \(expected)")
        }
    }

    let editor = FocusNode(role: kAXTextFieldRole)
    let password = FocusNode(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole)
    let table = FocusNode(role: kAXTableRole, selectionCount: 1)
    let group = FocusNode(role: kAXGroupRole)
    let search = FocusNode(role: kAXTextFieldRole, subrole: kAXSearchFieldSubrole)
    let sheet = FocusNode(role: kAXSheetRole)

    try check([], .unknown)
    try check([FocusNode(role: "")], .unknown)
    try check([FocusNode(role: kAXUnknownRole)], .unknown)
    try check([FocusNode(role: kAXMenuItemRole)], .unknown)
    try check([group], .content)
    try check([table], .content)
    try check([FocusNode(role: "AXWebArea")], .content)
    try check([FocusNode(role: "AXWebArea", canEditText: true)], .editing)
    try check([editor], .editing)
    try check([FocusNode(role: "AXTextArea")], .editing)
    try check([FocusNode(role: kAXComboBoxRole)], .editing)
    try check([password], .secure)
    try check([password], .secure, modal: true)
    try check([editor], .dialog, modal: true)
    try check([], .dialog, inWindow: sheet)
    try check([editor], .dialog, inWindow: FocusNode(role: kAXWindowRole, subrole: kAXDialogSubrole))
    try check([group, sheet], .dialog)

    try check([table], .finder, in: finder, selection: 1)
    try check([FocusNode(role: kAXCellRole), table], .finder, in: finder, selection: 1)
    try check([FocusNode(role: kAXListRole, selectionCount: 0)], .finder, in: finder)
    try check([FocusNode(role: kAXGridRole, selectionCount: 4)], .finder, in: finder, selection: 4)
    try check([FocusNode(role: kAXBrowserRole, selectionCount: 1)], .finder, in: finder, selection: 1)
    try check([FocusNode(role: kAXOutlineRole, subrole: kAXContentListSubrole, selectionCount: 2)],
              .finder, in: finder, selection: 2)
    try check([FocusNode(role: kAXOutlineRole, selectionCount: 1)], .content, in: finder)
    let scroll = FocusNode(role: kAXScrollAreaRole)
    let split = FocusNode(role: kAXSplitGroupRole)
    let list = FocusNode(role: kAXOutlineRole, selectionCount: 1, columnCount: 4)
    let listPath = [list, scroll, split, split]
    try check(listPath, .finder, in: finder, selection: 1)
    try check([editor] + listPath, .editing, in: finder)
    try check([password] + listPath, .secure, in: finder)
    try check(listPath, .dialog, in: finder, modal: true)
    try check([FocusNode(role: kAXOutlineRole, selectionCount: 0, columnCount: 1, hasHeader: true),
               scroll, split, split], .finder, in: finder)
    try check([FocusNode(role: kAXOutlineRole, selectionCount: 1, columnCount: 1),
               scroll, split], .content, in: finder)
    try check([FocusNode(role: kAXOutlineRole, selectionCount: 1), scroll, split, split], .content, in: finder)
    try check([FocusNode(role: kAXOutlineRole, subrole: "AXSourceList", selectionCount: 1, columnCount: 4),
               scroll, split], .content, in: finder)
    try check([list, scroll, FocusNode(role: kAXSplitGroupRole, subrole: "AXSidebar")], .content, in: finder)
    try check([list, scroll], .content, in: finder)
    try check(listPath, .content)

    try check([FocusNode(role: kAXListRole, subrole: "AXSourceList", selectionCount: 1)], .content, in: finder)
    try check([table, FocusNode(role: kAXToolbarRole)], .content, in: finder)
    try check([FocusNode(role: kAXTableRole)], .content, in: finder)
    try check([group], .content, in: finder, desktop: true)
    try check([FocusNode(role: kAXApplicationRole)], .content, in: finder, desktop: true)
    try check([table], .content, in: finder, desktop: true)
    try check([search, FocusNode(role: kAXToolbarRole)], .editing, in: finder)
    try check([editor, table], .editing, in: finder)
    try check([table, password], .secure, in: finder)
    try check([table], .dialog, in: finder, modal: true)
    try check([table, sheet], .dialog, in: finder)
}
