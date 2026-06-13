// Board granularity: each function as its own shape, or each file collapsed to one box
// with file→file links (aggregated from cross-file calls).
enum ViewMode {
    case function
    case file

    var toggled: ViewMode { self == .function ? .file : .function }
}
