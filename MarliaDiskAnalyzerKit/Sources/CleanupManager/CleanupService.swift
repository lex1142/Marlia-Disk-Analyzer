import Darwin
import DiskCore
import Foundation

/// Абстракция удаления — в тестах подменяется заглушкой, чтобы ничего не попадало в настоящую Корзину.
public protocol FileTrashing: Sendable {
    /// Перемещает элемент в Корзину и возвращает его новый адрес.
    func moveToTrash(_ url: URL) throws -> URL?
    /// Безвозвратное удаление. Используется только для элементов, уже лежащих в Корзине.
    func removePermanently(_ url: URL) throws
}

public struct SystemTrash: FileTrashing {
    public init() {}

    public func moveToTrash(_ url: URL) throws -> URL? {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        return resulting as URL?
    }

    public func removePermanently(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }
}

/// Выполняет удаление с многоуровневыми проверками.
///
/// Порядок для каждого элемента:
/// 1. набор элементов должен в точности совпадать с подтверждённым пользователем;
/// 2. подтверждение не старше `confirmationLifetime`;
/// 3. повторная проверка `SafetyPolicy` прямо перед удалением (файл мог быть заменён симлинком);
/// 4. файл не изменился после анализа (дата модификации);
/// 5. перемещение в Корзину; безвозвратно — только содержимое `~/.Trash` и только при явном согласии.
public final class CleanupService: Sendable {
    private let policy: any SafetyEvaluating
    private let trash: any FileTrashing
    private let trashDirectory: String
    private let confirmationLifetime: TimeInterval

    public init(
        policy: any SafetyEvaluating = SafetyPolicy(),
        trash: any FileTrashing = SystemTrash(),
        trashDirectory: String = UserPaths.homeSubpath(".Trash"),
        confirmationLifetime: TimeInterval = 600
    ) {
        self.policy = policy
        self.trash = trash
        self.trashDirectory = UserPaths.realPath(trashDirectory) ?? trashDirectory
        self.confirmationLifetime = confirmationLifetime
    }

    /// Предварительная проверка для UI: какие элементы политика пропустит.
    public func preflight(_ candidates: [CleanupCandidate]) -> (allowed: [CleanupCandidate], denied: [CleanupFailure]) {
        var allowed: [CleanupCandidate] = []
        var denied: [CleanupFailure] = []
        for candidate in candidates {
            switch policy.evaluate(path: candidate.path) {
            case .allowed: allowed.append(candidate)
            case .denied(let reason): denied.append(CleanupFailure(path: candidate.path, reason: reason))
            }
        }
        return (allowed, denied)
    }

    public func perform(
        _ candidates: [CleanupCandidate],
        confirmation: CleanupConfirmation,
        now: Date = Date()
    ) async throws -> CleanupReport {
        guard Set(candidates.map(\.id)) == confirmation.candidateIDs else {
            throw CleanupError.confirmationMismatch
        }
        guard now.timeIntervalSince(confirmation.confirmedAt) <= confirmationLifetime else {
            throw CleanupError.confirmationExpired
        }
        if candidates.contains(where: \.category.requiresPermanentDeletion) && !confirmation.allowsPermanentDeletion {
            throw CleanupError.permanentDeletionNotConfirmed
        }

        var report = CleanupReport()
        for candidate in candidates {
            if Task.isCancelled { break }
            let path = candidate.path

            if case .denied(let reason) = policy.evaluate(path: path) {
                report.failures.append(CleanupFailure(path: path, reason: reason))
                continue
            }
            if let failure = changedSinceAnalysis(candidate) {
                report.failures.append(failure)
                continue
            }

            do {
                if candidate.category.requiresPermanentDeletion {
                    let parent = UserPaths.realPath((path as NSString).deletingLastPathComponent) ?? ""
                    guard parent.isPath(inside: trashDirectory) else {
                        report.failures.append(CleanupFailure(path: path, reason: "Only items in the Trash can be deleted permanently"))
                        continue
                    }
                    try trash.removePermanently(candidate.url)
                    report.deletedPermanently.append(path)
                } else {
                    _ = try trash.moveToTrash(candidate.url)
                    report.trashed.append(path)
                }
                report.freedBytes &+= candidate.allocatedSize
            } catch {
                report.failures.append(CleanupFailure(path: path, reason: error.localizedDescription))
            }
        }
        return report
    }

    private func changedSinceAnalysis(_ candidate: CleanupCandidate) -> CleanupFailure? {
        var info = stat()
        guard lstat(candidate.path, &info) == 0 else {
            return CleanupFailure(path: candidate.path, reason: "Already deleted or moved")
        }
        if let expected = candidate.modified {
            let actual = TimeInterval(info.st_mtimespec.tv_sec)
            if abs(actual - expected.timeIntervalSince1970.rounded(.down)) > 1 {
                return CleanupFailure(path: candidate.path, reason: "Changed after analysis — skipped")
            }
        }
        return nil
    }
}
