import SwiftUI

struct PairView: View {
    @State private var code = ""
    @State private var working = false
    @State private var error: String?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 24) {
            Spacer()
            Text("Pair with your Mac").font(.title2.bold())
            Text("Run `multi-platform-broadcast-remote pair` on the Mac, then enter the six digit code it shows.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.system(size: 40, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .focused($focused)
                .onChange(of: code) { _, new in
                    code = String(new.filter(\.isNumber).prefix(6))
                }

            if let error {
                Text(error).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
            }

            Button {
                Task { await pair() }
            } label: {
                Group {
                    if working { ProgressView() } else { Text("Pair").bold() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(code.count != 6 || working)

            Spacer()
            Spacer()
        }
        .padding(28)
        .onAppear { focused = true }
        #if DEBUG && targetEnvironment(simulator)
        // simulator testing only: `simctl launch <sim> gd.leo.multi-platform-broadcast -pairCode 123456`
        .task {
            if let preset = UserDefaults.standard.string(forKey: "pairCode"), preset.count == 6 {
                code = preset
                await pair()
            }
        }
        #endif
    }

    private func pair() async {
        working = true
        error = nil
        do {
            let names = try await API.pair(code: code)
            UserDefaults.standard.set(names, forKey: "recipients")
        } catch {
            self.error = error.localizedDescription.sentenceCased
            code = ""
        }
        working = false
    }
}
