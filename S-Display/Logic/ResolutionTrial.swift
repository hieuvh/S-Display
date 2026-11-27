/// Runs a single trial against one display. Each live lookup is by the original display's UUID.
enum ResolutionTrial {
    enum Phase { case preview, keep, revert }

    @MainActor
    static func run(previous: RawMode, requested: RawMode, current: () -> RawMode?,
                    apply: (RawMode, Phase) async -> Bool, confirm: () async -> Bool) async {
        guard !previous.hasSameShape(as: requested) else { return }
        if await apply(requested, .preview) {
            let keep = await confirm()
            // A disconnect or an independent change ends our ownership of the trial.
            guard current()?.hasSameShape(as: requested) == true else { return }
            if keep, await apply(requested, .keep) { return }
        }
        if let live = current(), !live.hasSameShape(as: previous) {
            _ = await apply(previous, .revert)
        }
    }
}
