import SwiftUI

/// 向后兼容包装页：统一委托至 `ControllerSlotSheetView`（Slot 3 零裸 JSON 控制器设置与遥测页）。
struct LingboControllerSheetView: View {
    @ObservedObject var garageVM: GarageViewModel
    @ObservedObject var telemetryVM: TelemetryViewModel
    @ObservedObject var calibrationVM: CalibrationViewModel
    let isPushed: Bool

    init(
        garageVM: GarageViewModel,
        telemetryVM: TelemetryViewModel,
        calibrationVM: CalibrationViewModel,
        isPushed: Bool = false
    ) {
        self.garageVM = garageVM
        self.telemetryVM = telemetryVM
        self.calibrationVM = calibrationVM
        self.isPushed = isPushed
    }

    var body: some View {
        ControllerSlotSheetView(
            garageVM: garageVM,
            telemetryVM: telemetryVM,
            calibrationVM: calibrationVM,
            isPushed: isPushed
        )
    }
}
