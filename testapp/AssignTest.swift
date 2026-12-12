// Assign Test: the smallest possible iOS app (UIKit, no frameworks beyond the system's, no entitlements), used to check that signing and
// over-the-air install work on a phone independently of the real Assign app. MIT-style trivial sample code.
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let vc = UIViewController()
        vc.view.backgroundColor = UIColor(red: 0.31, green: 0.27, blue: 0.9, alpha: 1)
        let label = UILabel()
        label.text = "Assign Test\nInstalled and running"
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .white
        label.font = .systemFont(ofSize: 28, weight: .bold)
        label.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(label)
        NSLayoutConstraint.activate([label.centerXAnchor.constraint(equalTo: vc.view.centerXAnchor), label.centerYAnchor.constraint(equalTo: vc.view.centerYAnchor)])
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.rootViewController = vc
        w.makeKeyAndVisible()
        window = w
        return true
    }
}
