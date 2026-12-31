import Foundation
import LayaRuntime
import ServiceCore

// laya-ctl —— 统一控制入口（issue #15）。
//
// 这个入口存在的理由：开发机与自动化脚本要能用一条命令把服务弄起来，
// 而 Tray 与 CLI 共用同一套控制逻辑。所以这里只做"读事实 + 下命令"，
// 判断都在 ServiceCore 里（ServiceSession 与 ServiceController 共用一份判断）。

let usage = """
用法：
  laya-ctl doctor runtime [--bundle PATH] [--runtime PATH]
  laya-ctl service start [--bundle PATH] [--runtime PATH] [--host H] [--port N]
                         [--models a,b] [--no-preload] [--api-key KEY]
                         [--no-wait] [--timeout S]
  laya-ctl service stop [--api-key KEY]
  laya-ctl service restart [...同 start]
  laya-ctl service status [--api-key KEY] [--machine]
  laya-ctl logs [-n N] [-f]
  laya-ctl models
  laya-ctl download <repo_id> [--source hf|ms] [--files a,b] [--timeout S]
  laya-ctl downloads

例子：
  laya-ctl service start --bundle build/LayaSpike.app --models laya
  laya-ctl service status
  laya-ctl logs -f
  laya-ctl download mlx-community/Qwen2.5-7B-Instruct-4bit
  laya-ctl download qwen/Qwen2.5-7B-Instruct-GPTQ-Int4 --source ms
  laya-ctl downloads

退出码：
  0   成功
  1   用法错误：参数写错了，什么都没执行
  3   服务没在跑，或到点没到就绪
  78  环境不满足（EX_CONFIG）：这台机器上重试没有意义，不该进重启循环

"""

let words = Array(CommandLine.arguments.dropFirst())
let tail = Array(words.dropFirst())

switch (words.first ?? "", tail.first) {
case ("service", let verb?):
    exit(Commands.service(verb: verb, arguments: Arguments(Array(tail.dropFirst()))))
case ("logs", _):
    exit(Commands.logs(arguments: Arguments(tail)))
case ("models", _):
    exit(Commands.models(arguments: Arguments(tail)))
case ("download", _):
    exit(Commands.download(arguments: Arguments(tail)))
case ("downloads", _):
    exit(Commands.downloads(arguments: Arguments(tail)))
case ("doctor", "runtime"):
    exit(Commands.doctorRuntime(arguments: Arguments(tail)))
default:
    FileHandle.standardError.write(Data(usage.utf8))
    exit(1)
}
