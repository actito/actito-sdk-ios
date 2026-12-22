//
// Copyright (c) 2025 Actito. All rights reserved.
//

import UIKit

// private typealias ApplicationDidBecomeActive = @convention(c) (Any, Selector, UIApplication) -> Void
// private typealias ApplicationWillResignActive = @convention(c) (Any, Selector, UIApplication) -> Void
private typealias RespondsToSelector = @convention(c) (AnyObject, Selector, Selector) -> Bool
private typealias ObjectClass = @convention(c) (AnyObject, Selector) -> AnyClass?
private typealias ForwardingTarget = @convention(c) (AnyObject, Selector, Selector) -> AnyObject?
private typealias ApplicationDidRegisterForRemoteNotificationsWithDeviceToken = @convention(c) (Any, Selector, UIApplication, Data) -> Void
private typealias ApplicationDidFailToRegisterForRemoteNotificationsWithError = @convention(c) (Any, Selector, UIApplication, Error) -> Void
private typealias ApplicationDidReceiveRemoteNotification = @convention(c) (Any, Selector, UIApplication, [AnyHashable: Any], @escaping (UIBackgroundFetchResult) -> Void) -> Void
private typealias ApplicationOpenURL = @convention(c) (Any, Selector, UIApplication, URL, [UIApplication.OpenURLOptionsKey: Any]) -> Bool
private typealias ApplicationContinueUserActivity = @convention(c) (Any, Selector, UIApplication, NSUserActivity, ([UIUserActivityRestoring]?) -> Void) -> Bool

@MainActor
private enum AssociatedObjectKeys {
    static var originalClass = "Actito_OriginalClass"
    static var originalImplementations = "Actito_OriginalImplementations"
    static var interceptors = "Actito_Interceptors"
}
@MainActor
private var gOriginalAppDelegate: UIApplicationDelegate?

@MainActor
private var gAppDelegateSubClass: AnyClass?

@MainActor
public class ActitoSwizzler: NSProxy {
    private static var interceptors: [String: ActitoAppDelegateInterceptor] = [:]

    /// Using Swift's lazy evaluation of a static property we get the same
    /// thread-safety and called-once guarantees as dispatch_once provided.
    private static let runOnce: () = {
        weak var appDelegate = UIApplication.shared.delegate
        proxyAppDelegate(appDelegate)
    }()

    private static let runOnceRemoteNotifications: () = {
        createAPNSMethodImplementations()
    }()

    // Read from respondsToSelector:, which runs on any thread.
    nonisolated private static let remoteNotificationSelectors: [Selector] = [
        #selector(application(_:didRegisterForRemoteNotificationsWithDeviceToken:)),
        #selector(application(_:didFailToRegisterForRemoteNotificationsWithError:)),
        #selector(application(_:didReceiveRemoteNotification:fetchCompletionHandler:)),
    ]

    private static var launchObserver: NSObjectProtocol?

    public static func setup(withRemoteNotifications: Bool = false) {
        // The App Delegate isn't set yet when Actito is configured in a SwiftUI App's initializer. Retry after launch.
        guard UIApplication.shared.delegate != nil else {
            deferSetupUntilLaunch(withRemoteNotifications: withRemoteNotifications)
            return
        }

        // Let the property be initialized and run its block.
        _ = runOnce

        if withRemoteNotifications {
            _ = runOnceRemoteNotifications
        }
    }

    private static func deferSetupUntilLaunch(withRemoteNotifications: Bool) {
        guard launchObserver == nil else {
            return
        }

        logger.debug("The App Delegate is not available yet. Creating the App Delegate Proxy once the application finishes launching.")

        launchObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didFinishLaunchingNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                if let observer = launchObserver {
                    NotificationCenter.default.removeObserver(observer)
                    launchObserver = nil
                }

                setup(withRemoteNotifications: withRemoteNotifications)
            }
        }
    }

    public static func addInterceptor(_ interceptor: ActitoAppDelegateInterceptor) -> String? {
        let id = String(describing: type(of: interceptor))

        if ActitoSwizzler.interceptors[id] != nil {
            logger.debug("Interceptor '\(id)' is already registered. Replacing...")
        }

        // Save the interceptor.
        ActitoSwizzler.interceptors[id] = interceptor

        logger.debug("Interceptor saved with ID: '\(id)'")

        return id
    }

    public static func removeInterceptor(_ interceptor: ActitoAppDelegateInterceptor) {
        let id = String(describing: type(of: interceptor))

        if ActitoSwizzler.interceptors[id] == nil {
            logger.debug("Interceptor '\(id)' not registered. Skipping removal...")
            return
        }

        // Remove the interceptor.
        ActitoSwizzler.interceptors.removeValue(forKey: id)
    }

    private static func proxyAppDelegate(_ appDelegate: UIApplicationDelegate?) {
        guard let appDelegate = appDelegate else {
            logger.warning(
                "Could not create the App Delegate Proxy. The original App Delegate instance is nil."
            )
            return
        }

        gAppDelegateSubClass = createSubClass(from: appDelegate)
        reassignAppDelegate()
    }

    private static func reassignAppDelegate() {
        weak var delegate = UIApplication.shared.delegate
        UIApplication.shared.delegate = nil
        UIApplication.shared.delegate = delegate
        gOriginalAppDelegate = delegate
        // TODO: observe UIApplication
    }

    /// Creates a new subclass of the class of the given object and sets the isa value of the given object to the new subclass.
    /// Additionally this copies methods to that new subclass that allow us to intercept UIApplicationDelegate methods.
    /// This is better known as isa swizzling.
    ///
    /// - Parameter originalDelegate: The object to which you want to isa swizzle.
    /// - Returns: The new subclass.
    internal static func createSubClass(from originalDelegate: UIApplicationDelegate) -> AnyClass? {
        // type(of:) skips classes created at runtime, e.g. by other SDKs' proxies.
        guard let originalClass = object_getClass(originalDelegate) else {
            logger.warning("Could not create the App Delegate Proxy. The original class is unavailable.")
            return nil
        }

        // Skip a delegate whose class is hidden, e.g. by KVO: replacing that class breaks KVO.
        guard reportedClass(of: originalDelegate).map(ObjectIdentifier.init) == ObjectIdentifier(originalClass) else {
            logger.error("""
            Could not create the App Delegate Proxy. The App Delegate's class is unknown or hidden by a runtime hook, \
            e.g. because it is observed with KVO. Set the flag 'SWIZZLING_ENABLED' to NO on the ActitoOptions.plist and forward \
            the App Delegate events to Actito.
            """)
            return nil
        }

        let newClassName = "\(originalClass)_\(UUID().uuidString)"

        guard NSClassFromString(newClassName) == nil else {
            logger.warning("Could not create the App Delegate Proxy. The subclass already exists.")
            return nil
        }

        // Register the new class as subclass of the real one. Do not allocate more than the real class size.
        guard let subClass = objc_allocateClassPair(originalClass, newClassName, 0) else {
            logger.warning("Could not create the App Delegate Proxy. The subclass already exists.")
            return nil
        }

        // Add ActitoSwizzler's UIApplicationDelegate methods to the subclass and store the real implementations
        // so the invocations can be forwarded to the real ones.
        createMethodImplementations(in: subClass, originalClass: originalClass, originalDelegate: originalDelegate)

        // Override the description too so the custom class name will not show up.
        overrideDescription(in: subClass)

        // Store the original class in a fake property of the original delegate.
        // The static type also hides other SDKs' runtime classes from the description.
        let describedClass: AnyClass = type(of: originalDelegate)
        objc_setAssociatedObject(
            originalDelegate,
            &AssociatedObjectKeys.originalClass,
            describedClass,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )

        // The subclass size has to be exactly the same size with the original class size. The subclass
        // cannot have more ivars/properties than its superclass since it will cause an offset in memory
        // that can lead to overwriting the isa of an object in the next frame.
        guard class_getInstanceSize(originalClass) == class_getInstanceSize(subClass) else {
            logger.warning("""
            Could not create the App Delegate Proxy. \
            The original class' and subclass' sizes do not match.
            """)
            return nil
        }

        // Make the newly created class to be the subclass of the real App Delegate class.
        objc_registerClassPair(subClass)
        if object_setClass(originalDelegate, subClass) != nil {
            logger.info("""
            Successfully created the App Delegate Proxy. \
            To disable automatic proxy, set the flag 'SWIZZLING_ENABLED' to NO on the ActitoOptions.plist.
            """)
        }

        return subClass
    }

    private static func reportedClass(of object: AnyObject) -> AnyClass? {
        let selector = NSSelectorFromString("class")

        guard let runtimeClass = object_getClass(object),
              let method = class_getInstanceMethod(runtimeClass, selector)
        else {
            return nil
        }

        let implementation = unsafeBitCast(method_getImplementation(method), to: ObjectClass.self)

        return implementation(object, selector)
    }

    private static func createMethodImplementations(
        in subClass: AnyClass,
        originalClass: AnyClass,
        originalDelegate: UIApplicationDelegate
    ) {
        var originalImplementationsStore: [String: NSValue] = [:]

        //        // For applicationDidBecomeActive:
        //        proxyInstanceMethod(
        //            toClass: subClass,
        //            withSelector: #selector(applicationDidBecomeActive(_:)),
        //            fromClass: ActitoSwizzler.self,
        //            fromSelector: #selector(applicationDidBecomeActive(_:)),
        //            withOriginalClass: originalClass,
        //            storeOriginalImplementationInto: &originalImplementationsStore
        //        )
        //
        //        // For applicationWillResignActive:
        //        proxyInstanceMethod(
        //            toClass: subClass,
        //            withSelector: #selector(applicationWillResignActive(_:)),
        //            fromClass: ActitoSwizzler.self,
        //            fromSelector: #selector(applicationWillResignActive(_:)),
        //            withOriginalClass: originalClass,
        //            storeOriginalImplementationInto: &originalImplementationsStore
        //        )

        // For application(_:open:options:)
        proxyInstanceMethod(
            toClass: subClass,
            withSelector: NSSelectorFromString("application:openURL:options:"),
            fromClass: ActitoSwizzler.self,
            fromSelector: #selector(application(_:open:options:)),
            withOriginalClass: originalClass,
            storeOriginalImplementationInto: &originalImplementationsStore
        )

        // For #selector(application(_:continue:restorationHandler:))
        proxyInstanceMethod(
            toClass: subClass,
            withSelector: NSSelectorFromString("application:continueUserActivity:restorationHandler:"),
            fromClass: ActitoSwizzler.self,
            fromSelector: #selector(application(_:continue:restorationHandler:)),
            withOriginalClass: originalClass,
            storeOriginalImplementationInto: &originalImplementationsStore
        )

        // Store original implementations
        objc_setAssociatedObject(
            originalDelegate,
            &AssociatedObjectKeys.originalImplementations,
            originalImplementationsStore,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )
    }

    private static func createAPNSMethodImplementations() {
        guard let originalDelegate = gOriginalAppDelegate else {
            logger.error("Could not proxy APNS methods. The orignal App Delegate was nil.")
            return
        }

        guard let subClass = gAppDelegateSubClass else {
            logger.error("Could not proxy APNS methods. The subclass was nil.")
            return
        }

        proxyRemoteNotificationMethods(in: subClass, for: originalDelegate)

        // Let UIKit refresh the respondsToSelector: answers it cached when the delegate was set.
        reassignAppDelegate()
    }

    /// Adds the remote notification methods to the App Delegate subclass. They notify the interceptors, then call the
    /// App Delegate's previous implementation or, for SwiftUI, the adaptor's.
    internal static func proxyRemoteNotificationMethods(in subClass: AnyClass, for delegate: UIApplicationDelegate) {
        guard let originalClass = class_getSuperclass(subClass) else {
            logger.error("Could not proxy APNS methods. The original class was nil.")
            return
        }

        var originalImplementationsStore = objc_getAssociatedObject(
            delegate,
            &AssociatedObjectKeys.originalImplementations
        ) as? [String: NSValue] ?? [:]

        for selector in remoteNotificationSelectors {
            proxyInstanceMethod(
                toClass: subClass,
                withSelector: selector,
                fromClass: ActitoSwizzler.self,
                fromSelector: selector,
                withOriginalClass: originalClass,
                storeOriginalImplementationInto: &originalImplementationsStore
            )
        }

        objc_setAssociatedObject(
            delegate,
            &AssociatedObjectKeys.originalImplementations,
            originalImplementationsStore,
            .OBJC_ASSOCIATION_RETAIN_NONATOMIC
        )

        // SwiftUI's App Delegate would hide the added methods from UIKit's respondsToSelector: checks.
        overrideRespondsToSelector(in: subClass, originalClass: originalClass)
    }

    private static func overrideRespondsToSelector(in subClass: AnyClass, originalClass: AnyClass) {
        let selector = #selector(NSObject.responds(to:))

        guard let originalMethod = class_getInstanceMethod(originalClass, selector) else {
            logger.error("Could not proxy APNS methods. The original respondsToSelector: implementation was nil.")
            return
        }

        let originalImplementation = unsafeBitCast(method_getImplementation(originalMethod), to: RespondsToSelector.self)

        // Not main actor isolated: respondsToSelector: can be called from any thread.
        let implementation: @convention(block) @Sendable (AnyObject, Selector) -> Bool = { object, aSelector in
            remoteNotificationSelectors.contains(aSelector) ||
                originalImplementation(object, #selector(NSObject.responds(to:)), aSelector)
        }

        if !class_addMethod(subClass, selector, imp_implementationWithBlock(implementation), method_getTypeEncoding(originalMethod)) {
            logger.warning("Could not override respondsToSelector: as it already exists in the destination class.")
        }
    }

    private static func overrideDescription(in subClass: AnyClass) {
        // Override the description so the custom class name will not show up.
        addInstanceMethod(
            toClass: subClass,
            toSelector: #selector(description),
            fromClass: ActitoSwizzler.self,
            fromSelector: #selector(originalDescription)
        )
    }

    // swiftlint:disable:next function_parameter_count
    private static func proxyInstanceMethod(
        toClass destinationClass: AnyClass,
        withSelector destinationSelector: Selector,
        fromClass sourceClass: AnyClass,
        fromSelector sourceSelector: Selector,
        withOriginalClass originalClass: AnyClass,
        storeOriginalImplementationInto originalImplementationsStore: inout [String: NSValue]
    ) {
        addInstanceMethod(
            toClass: destinationClass,
            toSelector: destinationSelector,
            fromClass: sourceClass,
            fromSelector: sourceSelector
        )

        let sourceImplementation = methodImplementation(for: destinationSelector, from: originalClass)
        let sourceImplementationPointer = NSValue(pointer: UnsafePointer(sourceImplementation))

        let destinationSelectorStr = NSStringFromSelector(destinationSelector)
        originalImplementationsStore[destinationSelectorStr] = sourceImplementationPointer
    }

    private static func addInstanceMethod(
        toClass destinationClass: AnyClass,
        toSelector destinationSelector: Selector,
        fromClass sourceClass: AnyClass,
        fromSelector sourceSelector: Selector
    ) {
        let method = class_getInstanceMethod(sourceClass, sourceSelector)!
        let methodImplementation = method_getImplementation(method)
        let methodTypeEncoding = method_getTypeEncoding(method)

        if !class_addMethod(destinationClass, destinationSelector, methodImplementation, methodTypeEncoding) {
            logger.warning("""
            Could not add instance method with selector '\(destinationSelector)' as it already exists in the \
            destination class.
            """)
        }
    }

    private static func methodImplementation(for selector: Selector, from fromClass: AnyClass) -> IMP? {
        guard let method = class_getInstanceMethod(fromClass, selector) else {
            return nil
        }

        return method_getImplementation(method)
    }

    private static func originalMethodImplementation<T>(for selector: Selector, object: Any) -> T? {
        let originalImplementationsStore = objc_getAssociatedObject(
            object,
            &AssociatedObjectKeys.originalImplementations
        ) as? [String: NSValue]

        guard let pointer = originalImplementationsStore?[NSStringFromSelector(selector)],
              let pointerValue = pointer.pointerValue
        else {
            return nil
        }

        return unsafeBitCast(pointerValue, to: T.self)
    }

    /// Returns the App Delegate's previous implementation or, when it has none, its forwarding target's, like SwiftUI's
    /// adaptor. The target must implement the method itself, which rules out forwarding loops.
    private static func originalMethod<T>(for selector: Selector, object: Any) -> (receiver: Any, implementation: T)? {
        if let implementation: T = originalMethodImplementation(for: selector, object: object) {
            return (object, implementation)
        }

        // Use the runtime: self is statically an ActitoSwizzler, which isn't an NSObject.
        let object = object as AnyObject
        let forwardingSelector = #selector(NSObject.forwardingTarget(for:))

        guard let objectClass = object_getClass(object),
              let forwardingMethod = class_getInstanceMethod(objectClass, forwardingSelector)
        else {
            return nil
        }

        let forwardingTarget = unsafeBitCast(method_getImplementation(forwardingMethod), to: ForwardingTarget.self)

        guard let target = forwardingTarget(object, forwardingSelector, selector),
              target !== object,
              let targetClass = object_getClass(target),
              let method = class_getInstanceMethod(targetClass, selector)
        else {
            return nil
        }

        return (target, unsafeBitCast(method_getImplementation(method), to: T.self))
    }

    @objc private func originalDescription() -> String {
        guard
            let originalClass = objc_getAssociatedObject(self, &AssociatedObjectKeys.originalClass) as? AnyClass
        else {
            return ""
        }

        let originalClassName = NSStringFromClass(originalClass)
        let pointerHex = String(format: "%p", unsafeBitCast(self, to: Int.self))

        return "<\(originalClassName): \(pointerHex)>"
    }
}

extension ActitoSwizzler {
    //    @objc private func applicationDidBecomeActive(_ application: UIApplication) {
    //        ActitoSwizzler.interceptors.forEach { _, interceptor in
    //            interceptor.applicationDidBecomeActive?(application)
    //        }
    //
    //        let selector = #selector(applicationDidBecomeActive)
    //        let originalImplementation: ApplicationDidBecomeActive? = ActitoSwizzler.originalMethodImplementation(
    //            for: selector,
    //            object: self
    //        )
    //
    //        originalImplementation?(self, selector, application)
    //    }
    //
    //    @objc private func applicationWillResignActive(_ application: UIApplication) {
    //        ActitoSwizzler.interceptors.forEach { _, interceptor in
    //            interceptor.applicationWillResignActive?(application)
    //        }
    //
    //        let selector = #selector(applicationWillResignActive)
    //        let originalImplementation: ApplicationWillResignActive? = ActitoSwizzler.originalMethodImplementation(
    //            for: selector,
    //            object: self
    //        )
    //
    //        originalImplementation?(self, selector, application)
    //    }

    @objc private func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ActitoSwizzler.interceptors.forEach { _, interceptor in
            interceptor.application?(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
        }

        let selector = #selector(application(_:didRegisterForRemoteNotificationsWithDeviceToken:))
        let original: (receiver: Any, implementation: ApplicationDidRegisterForRemoteNotificationsWithDeviceToken)? =
            ActitoSwizzler.originalMethod(for: selector, object: self)

        if let original {
            original.implementation(original.receiver, selector, application, deviceToken)
        }
    }

    @objc private func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        ActitoSwizzler.interceptors.forEach { _, interceptor in
            interceptor.application?(application, didFailToRegisterForRemoteNotificationsWithError: error)
        }

        let selector = #selector(application(_:didFailToRegisterForRemoteNotificationsWithError:))
        let original: (receiver: Any, implementation: ApplicationDidFailToRegisterForRemoteNotificationsWithError)? =
            ActitoSwizzler.originalMethod(for: selector, object: self)

        if let original {
            original.implementation(original.receiver, selector, application, error)
        }
    }

    @objc private func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any], fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void) {
        let selector = #selector(application(_:didReceiveRemoteNotification:fetchCompletionHandler:))
        let original: (receiver: Any, implementation: ApplicationDidReceiveRemoteNotification)? =
            ActitoSwizzler.originalMethod(for: selector, object: self)

        let interceptorCompletionHandler: (UIBackgroundFetchResult) -> Void = { interceptorResult in
            guard let original else {
                completionHandler(interceptorResult)
                return
            }

            original.implementation(original.receiver, selector, application, userInfo, completionHandler)
        }

        let interceptorHandler = ActitoSwizzler.interceptors.values
            .compactMap { $0.application(_:didReceiveRemoteNotification:fetchCompletionHandler:) }
            .first

        guard let interceptorHandler else {
            interceptorCompletionHandler(.noData)
            return
        }

        interceptorHandler(application, userInfo, interceptorCompletionHandler)
    }

    @objc private func application(_ application: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any]) -> Bool {
        var interceptorsResult = false

        ActitoSwizzler.interceptors.forEach { _, interceptor in
            let result = interceptor.application?(application, open: url, options: options) ?? false
            interceptorsResult = interceptorsResult || result
        }

        let selector = NSSelectorFromString("application:openURL:options:")
        let originalImplementation: ApplicationOpenURL? =
        ActitoSwizzler.originalMethodImplementation(for: selector, object: self)

        let originalResult = originalImplementation?(self, selector, application, url, options) ?? false

        return interceptorsResult || originalResult
    }

    @objc private func application(_ application: UIApplication, continue userActivity: NSUserActivity, restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void) -> Bool {
        var interceptorsResult = false

        ActitoSwizzler.interceptors.forEach { _, interceptor in
            let result = interceptor.application?(application, continue: userActivity, restorationHandler: restorationHandler) ?? false
            interceptorsResult = interceptorsResult || result
        }

        let selector = NSSelectorFromString("application:continueUserActivity:restorationHandler:")
        let originalImplementation: ApplicationContinueUserActivity? =
        ActitoSwizzler.originalMethodImplementation(for: selector, object: self)

        let originalResult = originalImplementation?(self, selector, application, userActivity, restorationHandler) ?? false

        return interceptorsResult || originalResult
    }
}
