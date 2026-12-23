// M9 自动更新系统 — 完整 Swift 客户端更新管理器（v3，依据契约 v0.5，落实 R1/R2/R4/R6 + S1 流式落盘与流式哈希）
// 类名定为 ManorUpdateManager（严审 R6：避开废弃 ios-shell 的 UpdateManager 同名冲突）
// 覆盖完整主链路：拉取 manifest -> 语义化版本门控 -> 增量清单 -> 流式 downloadTask 落盘与 Range 断点续传
// -> 64KB 分块流式 SHA-256 校验（不整文件入内存）-> staging 自检 -> 原子切换指针 -> 加载自检/回滚 -> 旧版清理

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum UpdateStage: String, Codable, Sendable {
    case idle, checking, comparing, downloading, verifying, staged, applying, applied, rollingBack
}

public enum UpdateErrorCode: String, Codable, Sendable {
    case manifestFetchFailed = "MANIFEST_FETCH_FAILED"
    case minAppVersionUnsupported = "MIN_APP_VERSION_UNSUPPORTED"
    case downloadFailed = "DOWNLOAD_FAILED"
    case hashMismatch = "HASH_MISMATCH"
    case stagingValidationFailed = "STAGING_VALIDATION_FAILED"
    case postSwitchLoadFailed = "POST_SWITCH_LOAD_FAILED"
    case diskWriteFailed = "DISK_WRITE_FAILED"
}

public struct ManifestFileEntry: Codable, Sendable, Equatable {
    public let path: String
    public let sha256: String
    public let size: Int
    public let kind: String
}

public struct ResourceManifest: Codable, Sendable {
    public let manifestVersion: Int
    public let resourceVersion: String
    public let minAppVersion: String
    public let generatedAt: String
    public let changelog: String
    public let files: [ManifestFileEntry]
}

public struct VersionPointer: Codable, Sendable {
    public let resourceVersion: String
    public let dir: String
    public let appliedAt: String
    public let previousVersion: String
}

public final class ManorUpdateManager {
    public static let manifestTimeoutSeconds: TimeInterval = 5.0
    public static let streamChunkBytes: Int = 65_536
    public let rootDirectory: URL // Library/manor-resources/
    public let currentAppVersion: String
    public private(set) var stage: UpdateStage = .idle

    private let bus: EventBus?
    private let session: URLSession
    private let fm = FileManager.default

    /// 切换后由 M1/M2 注入的加载自检钩子：返回 false 则立即回滚到 previousVersion
    public var postSwitchSelfCheck: ((URL) -> Bool)?
    public var onAppUpgradeRequired: ((String) -> Void)?

    public init(
        rootDirectory: URL,
        currentAppVersion: String,
        bus: EventBus? = nil,
        session: URLSession = .shared
    ) {
        self.rootDirectory = rootDirectory
        self.currentAppVersion = currentAppVersion
        self.bus = bus
        self.session = session
    }

    // MARK: - EventBus 严格契约载荷发布（严审 R4：不私自扩展字段）

    private func emitAvailable(_ version: String) {
        bus?.publishUpdateAvailable(UpdatePayload(resourceVersion: version))
    }

    private func emitApplied(_ version: String) {
        bus?.publishUpdateApplied(UpdatePayload(resourceVersion: version))
    }

    private func emitFailed(_ version: String, code: UpdateErrorCode, message: String) {
        bus?.publishUpdateFailed(UpdateFailedPayload(
            resourceVersion: version,
            errorCode: code.rawValue,
            message: message
        ))
    }

    /// 语义化版本逐段数值比较（严禁字符串比较）
    public static func isAppVersion(_ current: String, atLeast required: String) -> Bool {
        let a = current.split(separator: ".").compactMap { Int($0) }
        let b = required.split(separator: ".").compactMap { Int($0) }
        let n = max(a.count, b.count)
        for i in 0..<n {
            let av = i < a.count ? a[i] : 0
            let bv = i < b.count ? b[i] : 0
            if av != bv { return av > bv }
        }
        return true
    }

    /// resourceVersion 数值排序键（YYYY.MM.DD-N -> (YYYY, MM, DD, N)，严审 R5 修复字典序错排）
    public static func resourceVersionSortKey(_ v: String) -> (Int, Int, Int, Int) {
        let mainAndSeq = v.split(separator: "-")
        let parts = (mainAndSeq.first ?? "").split(separator: ".").compactMap { Int($0) }
        let seq = mainAndSeq.count > 1 ? (Int(mainAndSeq[1]) ?? 0) : 0
        return (
            parts.count > 0 ? parts[0] : 0,
            parts.count > 1 ? parts[1] : 0,
            parts.count > 2 ? parts[2] : 0,
            seq
        )
    }

    public func computeDownloadList(local: ResourceManifest?, remote: ResourceManifest) -> [ManifestFileEntry] {
        let localMap = Dictionary(uniqueKeysWithValues: (local?.files ?? []).map { ($0.path, $0.sha256) })
        return remote.files.filter { localMap[$0.path] != $0.sha256 }
    }

    /// 原子切换版本指针（严审 R2 修复：首装 current.json 不存在时用 moveItem，存在时用 replaceItemAt）
    public func atomicWritePointer(_ pointer: VersionPointer) throws {
        let ptrURL = rootDirectory.appendingPathComponent("current.json")
        let tmpURL = rootDirectory.appendingPathComponent("current.json.tmp")
        let data = try JSONEncoder().encode(pointer)
        try fm.createDirectory(at: rootDirectory, withIntermediateDirectories: true)
        if fm.fileExists(atPath: tmpURL.path) {
            try fm.removeItem(at: tmpURL)
        }
        try data.write(to: tmpURL, options: .atomic)
        if fm.fileExists(atPath: ptrURL.path) {
            _ = try fm.replaceItemAt(ptrURL, withItemAt: tmpURL)
        } else {
            try fm.moveItem(at: tmpURL, to: ptrURL)
        }
    }

    public func readCurrentPointer() -> VersionPointer? {
        let ptrURL = rootDirectory.appendingPathComponent("current.json")
        guard let data = try? Data(contentsOf: ptrURL) else { return nil }
        return try? JSONDecoder().decode(VersionPointer.self, from: data)
    }

    /// 完整主链路：检查 -> 门控 -> 流式增量/续传下载 -> 流式 SHA256 校验 -> staging 自检 -> 原子切换 -> 加载自检/回滚 -> 清理旧版
    public func checkAndApply(baseURL: URL) async -> String {
        stage = .checking
        let curPtr = readCurrentPointer()
        let curVersionDir = curPtr.map { rootDirectory.appendingPathComponent("versions/\($0.dir)") }
        let curManifest: ResourceManifest? = curVersionDir.flatMap { dir in
            (try? Data(contentsOf: dir.appendingPathComponent("manifest.json")))
                .flatMap { try? JSONDecoder().decode(ResourceManifest.self, from: $0) }
        }

        // 1. 拉取远端 manifest
        let remote: ResourceManifest
        do {
            var req = URLRequest(url: baseURL.appendingPathComponent("manifest.json"), timeoutInterval: Self.manifestTimeoutSeconds)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await session.data(for: req)
            remote = try JSONDecoder().decode(ResourceManifest.self, from: data)
        } catch {
            stage = .idle
            return curPtr?.resourceVersion ?? ""
        }

        // 2. minAppVersion 门控
        guard Self.isAppVersion(currentAppVersion, atLeast: remote.minAppVersion) else {
            stage = .idle
            onAppUpgradeRequired?(remote.minAppVersion)
            emitFailed(remote.resourceVersion, code: .minAppVersionUnsupported, message: "需升级 App 至 \(remote.minAppVersion)")
            return curPtr?.resourceVersion ?? ""
        }

        stage = .comparing
        if curManifest?.resourceVersion == remote.resourceVersion {
            stage = .idle
            return remote.resourceVersion
        }

        let localMap = Dictionary(uniqueKeysWithValues: (curManifest?.files ?? []).map { ($0.path, $0.sha256) })
        emitAvailable(remote.resourceVersion)

        // 3. 准备 staging 目录，未变文件复用，变化文件流式下载（支持 Range 断点续传与 1 次重试）
        stage = .downloading
        let stageDir = rootDirectory.appendingPathComponent("staging/v\(remote.resourceVersion)")
        try? fm.createDirectory(at: stageDir, withIntermediateDirectories: true)
        do {
            for entry in remote.files {
                let dst = stageDir.appendingPathComponent(entry.path)
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                if localMap[entry.path] == entry.sha256, let prevDir = curVersionDir {
                    if fm.fileExists(atPath: dst.path) { try? fm.removeItem(at: dst) }
                    try fm.copyItem(at: prevDir.appendingPathComponent(entry.path), to: dst)
                    continue
                }
                let ok = await downloadWithResumeAndVerify(baseURL: baseURL, entry: entry, destination: dst)
                if !ok {
                    stage = .rollingBack
                    emitFailed(remote.resourceVersion, code: .hashMismatch, message: "校验或下载失败: \(entry.path)")
                    stage = .idle
                    return curPtr?.resourceVersion ?? ""
                }
            }

            // 4. staging 自检（流式校验全部文件齐备）
            stage = .verifying
            let manifestData = try JSONEncoder().encode(remote)
            try manifestData.write(to: stageDir.appendingPathComponent("manifest.json"), options: .atomic)
            guard verifyStagingDirectory(stageDir, manifest: remote) else {
                try? fm.removeItem(at: stageDir)
                stage = .rollingBack
                emitFailed(remote.resourceVersion, code: .stagingValidationFailed, message: "staging 目录完整性校验失败")
                stage = .idle
                return curPtr?.resourceVersion ?? ""
            }
            stage = .staged

            // 5. 移动至 versions/ 并原子切换 current.json
            stage = .applying
            let targetDir = rootDirectory.appendingPathComponent("versions/v\(remote.resourceVersion)")
            try? fm.removeItem(at: targetDir)
            try fm.createDirectory(at: targetDir.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: stageDir, to: targetDir)

            let newPtr = VersionPointer(
                resourceVersion: remote.resourceVersion,
                dir: "v\(remote.resourceVersion)",
                appliedAt: ISO8601DateFormatter().string(from: Date()),
                previousVersion: curPtr?.resourceVersion ?? ""
            )
            try atomicWritePointer(newPtr)

            // 6. 切换后加载自检；不过则立即回滚至 previousVersion
            if let checker = postSwitchSelfCheck, !checker(targetDir) {
                stage = .rollingBack
                if let oldPtr = curPtr {
                    try? atomicWritePointer(oldPtr)
                }
                emitFailed(remote.resourceVersion, code: .postSwitchLoadFailed, message: "切换后加载自检失败已自动回滚")
                stage = .idle
                return curPtr?.resourceVersion ?? ""
            }

            // 7. 旧版清理：仅保留当前版与上一版（回滚槽）
            pruneOldVersions(keeping: Set([newPtr.dir, curPtr?.dir].compactMap { $0 }))
            stage = .applied
            emitApplied(remote.resourceVersion)
            return remote.resourceVersion
        } catch {
            stage = .rollingBack
            emitFailed(remote.resourceVersion, code: .diskWriteFailed, message: error.localizedDescription)
            stage = .idle
            return curPtr?.resourceVersion ?? ""
        }
    }

    /// S1 流式落盘 + Range 续传 + 流式 SHA256：不整文件读入内存；仅当大小已满但哈希不符时清理 .part
    private func downloadWithResumeAndVerify(baseURL: URL, entry: ManifestFileEntry, destination: URL) async -> Bool {
        let partURL = destination.appendingPathExtension("part")
        for _ in 0..<2 {
            var req = URLRequest(url: baseURL.appendingPathComponent(entry.path), timeoutInterval: 30.0)
            let existingSize = fileSize(partURL)
            if existingSize > 0 && existingSize < entry.size {
                req.setValue("bytes=\(existingSize)-", forHTTPHeaderField: "Range")
            }
            guard let (tempURL, resp) = try? await session.download(for: req) else { continue }
            defer { try? fm.removeItem(at: tempURL) }
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 200
            if status == 206, existingSize > 0 {
                appendFileStreaming(from: tempURL, to: partURL)
            } else {
                try? fm.removeItem(at: partURL)
                try? fm.moveItem(at: tempURL, to: partURL)
            }
            let currentSize = fileSize(partURL)
            if currentSize == entry.size {
                if sha256FileStreaming(partURL) == entry.sha256 {
                    try? fm.removeItem(at: destination)
                    try? fm.moveItem(at: partURL, to: destination)
                    return true
                }
                // 仅在大小已满但哈希不符时清 .part；未下完则保留 .part 供下次续传
                try? fm.removeItem(at: partURL)
            } else if currentSize > entry.size {
                try? fm.removeItem(at: partURL)
            }
        }
        return false
    }

    private func verifyStagingDirectory(_ dir: URL, manifest: ResourceManifest) -> Bool {
        for entry in manifest.files {
            let fileURL = dir.appendingPathComponent(entry.path)
            guard fileSize(fileURL) == entry.size,
                  sha256FileStreaming(fileURL) == entry.sha256 else {
                return false
            }
        }
        return true
    }

    private func fileSize(_ url: URL) -> Int {
        (try? fm.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
    }

    private func appendFileStreaming(from src: URL, to dst: URL) {
        guard let reader = try? FileHandle(forReadingFrom: src),
              let writer = try? FileHandle(forWritingTo: dst) else { return }
        defer {
            try? reader.close()
            try? writer.close()
        }
        _ = try? writer.seekToEnd()
        while let chunk = try? reader.read(upToCount: Self.streamChunkBytes), !chunk.isEmpty {
            try? writer.write(contentsOf: chunk)
        }
    }

    private func pruneOldVersions(keeping keepDirs: Set<String>) {
        let versionsDir = rootDirectory.appendingPathComponent("versions")
        guard let items = try? fm.contentsOfDirectory(at: versionsDir, includingPropertiesForKeys: nil) else { return }
        for item in items where !keepDirs.contains(item.lastPathComponent) {
            try? fm.removeItem(at: item)
        }
    }

    /// 64KB 分块流式 SHA-256 哈希，避免大文件峰值内存暴涨
    private func sha256FileStreaming(_ url: URL) -> String {
        #if canImport(CryptoKit)
        guard let reader = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? reader.close() }
        var hasher = SHA256()
        while let chunk = try? reader.read(upToCount: Self.streamChunkBytes), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        #else
        return ""
        #endif
    }
}
