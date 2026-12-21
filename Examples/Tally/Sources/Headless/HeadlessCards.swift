import ClaudeMortise
import SwiftUI

struct PermissionCard: View {
  let request: AgentPermissionRequest
  let answer: (AgentPermissionAnswer) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(request.toolName).font(.headline)

      if let detail = request.detail {
        Text(detail)
          .font(.callout.monospaced())
          .textSelection(.enabled)
      }

      HStack {
        Button("Allow once") { answer(.allowOnce) }

        if !request.alwaysAllowRules.isEmpty {
          Button("Always allow") { answer(.allowAlways) }
            .help(request.alwaysAllowRules.joined(separator: "\n"))
        }

        Button("Deny", role: .destructive) { answer(.deny) }
      }
    }
    .headlessCard()
  }
}

struct QuestionCard: View {
  let request: AgentQuestionRequest
  let answer: (AgentQuestionAnswer) -> Void

  @State private var picks: [String: [String]] = [:]

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(request.questions, id: \.question) { question in
        VStack(alignment: .leading, spacing: 4) {
          Text(question.question).font(.headline)

          ForEach(question.options, id: \.label) { option in
            Toggle(isOn: isPicked(option, for: question)) {
              Text(option.label)
              Text(option.detail)
            }
          }
        }
      }

      HStack {
        Button("Answer") { answer(.answered(optionLabelsByQuestion: picks)) }
          .disabled(request.questions.contains { picks[$0.question, default: []].isEmpty })

        Button("Decline", role: .destructive) { answer(.declined) }
      }
    }
    .headlessCard()
  }

  private func isPicked(_ option: AgentQuestionOption, for question: AgentQuestion) -> Binding<Bool> {
    Binding {
      picks[question.question, default: []].contains(option.label)
    } set: { isPicked in
      let others = picks[question.question, default: []].filter { $0 != option.label }
      let kept = question.allowsSeveral ? others : []

      picks[question.question] = isPicked ? kept + [option.label] : kept
    }
  }
}

struct PlanCard: View {
  private static let tallestPlan: CGFloat = 240

  let proposal: AgentPlanProposal
  let answer: (AgentPlanAnswer) -> Void

  @State private var note = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ScrollView {
        Text(proposal.plan)
          .textSelection(.enabled)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(maxHeight: Self.tallestPlan)

      TextField("Note", text: $note)
        .textFieldStyle(.roundedBorder)

      HStack {
        Button("Approve") { answer(.approved) }

        Button("Revise") { answer(.revise(note: note)) }
          .disabled(note.isEmpty)

        Button("Reject", role: .destructive) { answer(.rejected) }
      }
    }
    .headlessCard()
  }
}

extension View {
  fileprivate func headlessCard() -> some View {
    padding()
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.quaternary, in: .rect(cornerRadius: 8))
      .padding([.horizontal, .top])
  }
}
