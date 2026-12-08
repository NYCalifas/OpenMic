import OpenMicCore
import SwiftUI
import WatchKit

/// To-dos › Mine (mockup W6). Checking one plays a haptic and slides it away
/// after about 1.2 s, like on iPhone; tap again before then to undo.
struct TodosView: View {
    @Environment(WatchLink.self) private var link
    @State private var checked: Set<UUID> = []

    var body: some View {
        let todos = link.snapshot.todos
        Group {
            if todos.isEmpty {
                ContentUnavailableView("All done", systemImage: "checkmark.circle",
                                       description: Text("To-dos for you show up here."))
            } else {
                List(todos) { todo in
                    row(todo)
                }
            }
        }
        .navigationTitle("Mine")
    }

    private func row(_ todo: WatchTodo) -> some View {
        let isChecked = checked.contains(todo.id)
        return Button {
            toggle(todo)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isChecked ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isChecked ? .green : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(todo.task).strikethrough(isChecked)
                    if !todo.detail.isEmpty {
                        Text(todo.detail).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .opacity(isChecked ? 0.6 : 1)
        .accessibilityAddTraits(isChecked ? .isSelected : [])
    }

    private func toggle(_ todo: WatchTodo) {
        if checked.contains(todo.id) {
            checked.remove(todo.id)             // undo before it's sent
            return
        }
        checked.insert(todo.id)
        WKInterfaceDevice.current().play(.success)
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            guard checked.contains(todo.id) else { return }
            link.completeTodo(todo.id, done: true)
        }
    }
}
