import Foundation
import LayaRuntime

// laya-ctl —— 开发机与 CI 上的检查入口。
//
//   laya-ctl doctor runtime [--bundle PATH] [--runtime PATH]
//
// 退出码：0 支持 / 78 环境不满足（EX_CONFIG）/ 1 用法错误。
// 78 与 packaging/scripts/check_env.sh 同一套语义：环境不满足与"服务崩了"
// 是两类故障，前者重试没有意义，调用方要停在错误态而不是重启循环。

func argumentValue(_ name: String) -> String? {
    guard let index = CommandLine.arguments.firstIndex(of: name),
          index + 1 < CommandLine.arguments.count
    else { return nil }
    return CommandLine.arguments[index + 1]
}

let arguments = CommandLine.arguments
guard arguments.contains("doctor"), arguments.contains("runtime") else {
    FileHandle.standardError.write(Data("用法：laya-ctl doctor runtime [--bundle PATH] [--runtime PATH]\n".utf8))
    exit(1)
}

let bundle = argumentValue("--bundle").map { URL(fileURLWithPath: $0) }
// 只认命令行参数，不读 LAYA_RUNTIME_DIR：这台机器上残留的环境变量
// 不该改变"用哪个 Python"这个判断。
let override = argumentValue("--runtime")

switch RuntimeResolver.resolve(bundleURL: bundle, override: override) {
case .success(let layout):
    print("runtime  \(layout.root.path)")
    print("python   \(layout.interpreter.path)")
    print("site     \(layout.sitePackages.path)")
    print("abi      python\(layout.layerABI)")
    exit(0)
case .failure(let error):
    print("不支持：\(error)")
    exit(78)
}
