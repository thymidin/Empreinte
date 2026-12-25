// Updates the sudo module like the app does, with the password of another administrator. Run by tests/mac.sh.

import Foundation

enum EmpreinteApp {
    static let version = "test"
}

let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
let problem = await SudoSupport.run(.updateProgram, password: Data(input.utf8), account: CommandLine.arguments[1])
print(problem ?? "updated")
exit(problem == nil ? 0 : 1)
