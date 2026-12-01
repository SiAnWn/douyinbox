import Foundation
import LocalAuthentication

// MARK: - 共用面容闸 (v1.10.188)
// 私密与画廊同一把锁: 生物特征优先, 无面容退系统密码; authing 旗防"系统人脸面板
// 把 App 挤进后台 -> 离开即锁观察者误补锁"的自锁追尾。
enum FaceAuth {
    private(set) static var authing = false

    static func verify(_ reason: String, done: @escaping (Bool) -> Void) {
        let ctx = LAContext()
        var err: NSError?
        let policy: LAPolicy
        if ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err) {
            policy = .deviceOwnerAuthenticationWithBiometrics
        } else if ctx.canEvaluatePolicy(.deviceOwnerAuthentication, error: &err) {
            policy = .deviceOwnerAuthentication
        } else {
            DispatchQueue.main.async { done(false) }
            return
        }
        authing = true
        ctx.evaluatePolicy(policy, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                authing = false
                done(ok)
            }
        }
    }
}
