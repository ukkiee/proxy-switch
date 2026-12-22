import SwiftUI
import ProxySwitchCore
import ProxySwitchPresentation

/// One address field with a method menu; the answer shows below it in a few
/// lines once Return or the button is pressed.
struct AddressTestSection: View {
    @Bindable var store: PanelStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(Copy.addressTestTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            HStack(spacing: 6) {
                Picker(Copy.addressTestMethodLabel, selection: $store.addressTestMethod) {
                    ForEach(Copy.methodMenuGroups, id: \.self) { group in
                        if group != Copy.methodMenuGroups.first { Divider() }
                        ForEach(group, id: \.self) { method in
                            Text(method.rawValue).tag(method)
                        }
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                TextField(Copy.addressTestPlaceholder, text: $store.addressTestText)
                    .compactPanelField(label: Copy.addressTestFieldLabel)
                    .font(.system(size: 11))
                    .onSubmit { store.runAddressTest() }
                Button(Copy.addressTestRun) { store.runAddressTest() }
            }
            switch store.addressTestShown {
            case .lines(let lines)?:
                VStack(alignment: .leading, spacing: 2) {
                    Text(lines.headline)
                        .foregroundStyle(lines.verdict == .taken ? .primary : .secondary)
                    if let adds = lines.adds { Note(adds) }
                    if let passed = lines.passedOver { Note(passed) }
                }
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
                if lines.asksGraphQLName {
                    HStack(spacing: 6) {
                        Text(Copy.addressTestGraphQLLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField(Copy.addressTestGraphQLPlaceholder, text: $store.addressTestGraphQL)
                            .compactPanelField(label: Copy.addressTestGraphQLLabel)
                            .font(.system(size: 11))
                            .autocorrectionDisabled()
                            .onSubmit { store.runAddressTest() }
                    }
                    if let error = lines.graphQLNameError { ErrorLine(error) }
                }
            case .refused(let reason)?:
                ErrorLine(reason)
            case nil:
                Note(Copy.addressTestNote)
            }
        }
    }
}
