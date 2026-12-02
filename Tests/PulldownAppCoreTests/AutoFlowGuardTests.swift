import PulldownAppCore
import Testing

// FM2 / SEC-1: the destructive `--auto-flow` steps must only run against a fake device.
@Suite struct AutoFlowGuardTests {
    @Test(arguments: ["freeup", "freeup-result"])
    func freeUpStepsNeedFakeDevice(step: String) {
        #expect(AutoFlowGuard.allows(step: step, fakeDevice: false) == false)
        #expect(AutoFlowGuard.allows(step: step, fakeDevice: true))
    }

    @Test(arguments: ["plan", "progress", "interrupted", "resume"])
    func nonDestructiveStepsAlwaysAllowed(step: String) {
        #expect(AutoFlowGuard.allows(step: step, fakeDevice: false))
        #expect(AutoFlowGuard.allows(step: step, fakeDevice: true))
    }

    // M8.5: `--seed-demo` writes into the library, so it needs `--fake-device` too.
    @Test func seedDemoNeedsFakeDevice() {
        #expect(AutoFlowGuard.allowsSeedDemo(fakeDevice: false) == false)
        #expect(AutoFlowGuard.allowsSeedDemo(fakeDevice: true))
    }
}
