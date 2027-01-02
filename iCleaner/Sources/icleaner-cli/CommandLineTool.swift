import CleanCore
import Foundation

/// 只读命令行，供开发和评审核对扫描结果
@main
struct CommandLineTool {
    static let usage = """
    用法：icleaner-cli scan [--json] [--rule <规则 ID>]
          icleaner-cli rehearse [--rule <规则 ID>]
    scan 只扫描；rehearse 扫描后把可清理的项演练一遍。都不修改任何文件，也不写日志。
    """

    static func main() async {
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard let command = arguments.first, ["scan", "rehearse"].contains(command) else { fail(usage) }
        arguments.removeFirst()

        var asJSON = false
        var rules = RuleCatalog.all
        while !arguments.isEmpty {
            switch arguments.removeFirst() {
            case "--json" where command == "scan":
                asJSON = true
            case "--rule":
                guard let id = arguments.first, let rule = RuleCatalog.all.first(where: { $0.id == id }) else {
                    fail("规则 ID 无效，可用：\n" + RuleCatalog.all.map { "  " + $0.id }.joined(separator: "\n"))
                }
                arguments.removeFirst()
                rules = [rule]
            default:
                fail(usage)
            }
        }

        do {
            let report = try await CleanScanner(environment: .live()).scan(rules: rules)
            guard command == "scan" else { return print(describe(try await CleanExecutor(environment: .live()).run(report.readyItems))) }
            print(asJSON ? String(decoding: try report.json(), as: UTF8.self) : describe(report))
        } catch {
            fail("扫描失败：\(error)")
        }
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(2)
    }

    static func describe(_ report: CleanReport) -> String {
        report.items.map { item in
            let action = item.item.action == .delete ? "直接删除" : "废纸篓"
            return "\(item.outcome == .wouldClean ? "通过" : "跳过") [\(action)] \(item.item.title)　\(item.item.name)" + (item.message.map { "（\($0)）" } ?? "")
        }.joined(separator: "\n")
    }

    static func describe(_ report: ScanReport) -> String {
        var lines: [String] = []
        var tier: CleanTier?
        for result in report.results {
            if result.rule.tier != tier {
                tier = result.rule.tier
                lines.append("\n== 第 \(result.rule.tier.rawValue) 档　\(result.rule.tier.title)")
            }
            let action = switch result.rule.action {
            case .delete: "直接删除"
            case .trash: "废纸篓"
            case .reportOnly: "只报告"
            }
            let access = switch result.access {
            case .readable: result.items.isEmpty ? "没有可列出的内容" : ""
            case .notFound: "不存在"
            case .permissionDenied: "无法读取"
            case .blocked: result.reasons.map(\.message).joined(separator: "；")
            case .disabled: "已在配置里停用"
            }
            lines.append("\(result.rule.title) [\(action)] \(access)")
            for item in result.items {
                let state = switch item.state {
                case .ready: "可清理"
                case .blocked: "跳过　"
                case .kept: "保留　"
                case .reportOnly: "只显示"
                }
                let size = item.manifests.isEmpty ? "" : (item.isSizeComplete ? "" : "至少") + "占用 \(format(item.allocatedBytes))" + (item.state == .ready ? "，预计释放 \(format(item.reclaimableBytes))" : "")
                let reasons = item.reasons.isEmpty ? "" : "（" + item.reasons.map(\.message).joined(separator: "；") + "）"
                lines.append("  \(state) \(item.name)  \(size)\(reasons)")
            }
        }
        lines.append("")
        for tier in CleanTier.allCases where tier != .viewOnly {
            lines.append("第 \(tier.rawValue) 档可清理，预计释放 \(format(report.reclaimableBytes(in: tier)))\(tier.action == .trash ? "（清空废纸篓后）" : "")")
        }
        if let problem = report.configProblem { lines.append("配置文件无效：\(problem)") }
        if let problem = report.usageProblem { lines.append(problem) }
        return lines.joined(separator: "\n")
    }

    static func format(_ bytes: Int64) -> String { bytes.formatted(.byteCount(style: .file)) }
}
