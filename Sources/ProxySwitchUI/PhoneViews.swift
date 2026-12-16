import CoreImage
import CoreImage.CIFilterBuiltins
import ProxySwitchApplication
import ProxySwitchCore
import ProxySwitchPresentation
import SwiftUI

/// The phone connection: its switch, the pairing QR code, the steps on the
/// phone and the devices let in.
struct PhoneScreen: View {
    @Bindable var store: PanelStore

    private var phone: PhoneStatus? { store.situation.status.phone }

    var body: some View {
        ScreenFrame {
            SubscreenHeader(title: Copy.phoneTitle, back: { store.back() }) {
                Toggle("", isOn: Binding(get: { store.pendingPhone ?? (phone != nil) }, set: { store.actions?.setPhone($0) }))
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel(Text(Copy.phoneToggle))
            }
        } middle: {
            VStack(alignment: .leading, spacing: 12) {
                if let failure = store.phoneFailure { ErrorLine(failure) }
                if let phone {
                    if phone.state == .waiting {
                        Note(Copy.phoneWaiting)
                    } else {
                        steps(phone)
                        devices(phone)
                    }
                } else {
                    Text(Copy.phoneToggle).font(.callout.weight(.medium))
                    Note(Copy.phoneIntro)
                    if let ended = store.situation.status.phoneEnded {
                        Label(Copy.phoneEnded(ended), systemImage: "iphone.slash").font(.caption).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Label(Copy.phoneWarning, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.callout)
        .controlSize(.small)
        // Only while this screen shows and the connection is open: a phone
        // that opened the QR code appears without a timer running otherwise.
        .task(id: phone?.state == .open) {
            guard phone?.state == .open else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { break }
                store.actions?.refreshPhone()
            }
        }
    }

    @ViewBuilder private func steps(_ phone: PhoneStatus) -> some View {
        Step(number: 1, text: Copy.phoneStepScan)
        HStack(alignment: .center, spacing: 12) {
            QRCodeView(text: phone.pairURL)
            VStack(alignment: .leading, spacing: 6) {
                Note(phone.pairURL == nil ? Copy.phoneCodeExpired : Copy.phoneCodeNote(minutes: Int(PhoneLink.pairingLifetime.components.seconds / 60)))
                Button(Copy.phoneNewCode) { store.actions?.newPhonePairing() }
            }
        }
        .padding(.leading, 22)
        Step(number: 2, text: Copy.phoneStepCertificate)
        VStack(alignment: .leading, spacing: 4) {
            Note(Copy.phoneStepIOS)
            Note(Copy.phoneStepAndroid)
        }
        .padding(.leading, 22)
        Step(number: 3, text: Copy.phoneStepProxy)
        ShellLineView(line: phone.pacURL) { store.actions?.copy(phone.pacURL) }
            .padding(.leading, 22)
        Note(Copy.phoneFirewall)
        let wide = PhoneReach.wildcardPassthroughHosts(store.situation.status)
        if !wide.isEmpty {
            Label(Copy.phoneWildcardPassthrough(wide), systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func devices(_ phone: PhoneStatus) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(Copy.phoneDevices)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if phone.devices.isEmpty {
                Note(Copy.phoneNoDevices)
            }
            ForEach(phone.devices, id: \.self) { device in
                HStack {
                    DeviceLine(address: device, label: phone.labels[device])
                    Spacer(minLength: 8)
                    Button(Copy.phoneDisconnect, role: .destructive) { store.actions?.disconnectPhone(device) }
                }
            }
        }
    }
}

/// One device let in: its kind (and model) first and its address in small
/// grey, or the address alone while its kind is not known. A long model is
/// cut at the end so the disconnect button keeps its place.
private struct DeviceLine: View {
    let address: String
    let label: PhoneDeviceLabel?

    var body: some View {
        if let name = label?.name {
            Label {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text(address)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            } icon: {
                Image(systemName: Self.symbol(label?.kind))
            }
            .accessibilityElement(children: .combine)
        } else {
            Label(address, systemImage: Self.symbol(label?.kind))
                .font(.system(.callout, design: .monospaced))
        }
    }

    static func symbol(_ kind: PhoneDeviceLabel.Kind?) -> String {
        switch kind {
        case .iPad: "ipad"
        case .android: "smartphone"
        case .iPhone, .other, nil: "iphone"
        }
    }
}

private struct Step: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 14, height: 14)
                .background(Color.primary.opacity(0.08), in: Circle())
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The QR code, drawn by CoreImage with square modules and no smoothing; a
/// blank square while there is no code.
struct QRCodeView: View {
    let text: String?
    static let side: CGFloat = 132

    var body: some View {
        Group {
            if let text, let image = Self.image(for: text) {
                Image(decorative: image, scale: 1)
                    .interpolation(.none)
                    .resizable()
            } else {
                Image(systemName: "qrcode")
                    .resizable()
                    .padding(28)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .padding(6)
        .background(Color.white, in: RoundedRectangle(cornerRadius: PanelLook.innerCornerRadius, style: .continuous))
        .accessibilityLabel(Text(Copy.phoneStepScan))
    }

    static func image(for text: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 8, y: 8))
        return CIContext(options: [.useSoftwareRenderer: false]).createCGImage(scaled, from: scaled.extent)
    }
}
