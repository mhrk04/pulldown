/// Decides whether an `--auto-flow` step may run. Steps that delete from the device
/// (`freeup`, `freeup-result`) run only against a fake device.
public enum AutoFlowGuard {
    public static let deletionSteps: Set<String> = ["freeup", "freeup-result"]
    public static func allows(step: String, fakeDevice: Bool) -> Bool {
        fakeDevice || !deletionSteps.contains(step)
    }

    /// `--seed-demo` writes generated photos into the library, so it runs only with `--fake-device`.
    public static func allowsSeedDemo(fakeDevice: Bool) -> Bool {
        fakeDevice
    }
}
