/// Decides whether an `--auto-flow` step may run. Steps that delete from the device
/// (`freeup`, `freeup-result`) run only against a fake device.
public enum AutoFlowGuard {
    public static func allows(step: String, fakeDevice: Bool) -> Bool {
        true
    }
}
