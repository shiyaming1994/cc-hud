import Foundation

/// 全屏动画闸门：同一时间只放行一个全屏动画，其余按先来后到排队，绝不叠在一起。
/// 完成动画、通知动画共用 AppDelegate 里的同一个闸门，各用自己固定的 owner 名。
///
/// 约定：拿到闸门（acquire 的 body 被执行）的一方，每条收尾路径都要 release——播完、
/// 被打断、没东西可播都算。闸门没有超时兜底，漏一条，后面排队的动画就永远播不了。
///
/// 可重入：acquire / release 先把自己的状态（holder、等待队列）改好，再执行 body，
/// 所以 body 里可以直接调回闸门（比如放行后发现没东西可播，当场 release）。
@MainActor
public final class FullscreenGate {
    /// 当前占用者；空闲时为 nil。空闲时等待队列一定是空的。
    public private(set) var holder: String?
    private var waiters: [(owner: String, body: @MainActor () -> Void)] = []

    public init() {}

    /// 空闲就占用并立刻执行 body；忙就排到队尾，等前面的 release 后轮到它。
    public func acquire(_ owner: String, _ body: @escaping @MainActor () -> Void) {
        guard holder == nil else {
            waiters.append((owner, body))
            return
        }
        holder = owner
        body()
    }

    /// 只有当前占用者能释放，别人调用被忽略。释放后立刻叫起排队的下一个：占用并执行它的 body。
    public func release(_ owner: String) {
        guard holder == owner else { return }
        guard !waiters.isEmpty else {
            holder = nil
            return
        }
        let next = waiters.removeFirst()
        holder = next.owner
        next.body()
    }

    /// 撤掉这个 owner 还在排队的请求。不影响它已经占着的闸门（占着的要自己 release）。
    public func cancelPending(_ owner: String) {
        waiters.removeAll { $0.owner == owner }
    }
}
