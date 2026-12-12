import SwiftUI

struct CountView: View {
  let count: Int
  let agentState: TerminalSession.AgentState

  var body: some View {
    VStack(spacing: 16) {
      Text(count, format: .number)
        .font(.system(.largeTitle, design: .rounded, weight: .bold))
        .monospacedDigit()
        .contentTransition(.numericText())
        .animation(.default, value: count)

      Label(agentState.title, systemImage: agentState.symbol)
        .font(.headline)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .padding()
  }
}
