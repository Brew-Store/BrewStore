// BruTabRefreshSpinner.swift
//
// BrewStore — the source-refresh spinning wheel, badge-style on
// the Sources tab bar icon (v1.3.2 build 37).
//
// Devon clarified the placement (2026-12-13): "i meant the
// spinning wheel would be on the top right of the sources tab's
// icon" — overlaying the top-right corner of the Sources icon
// in the tab bar, like a badge, visible from every tab while
// sources refresh. Build 36 put the wheel in the Sources and
// Today toolbars; those are gone, this is the one wheel.
//
// SwiftUI's TabView has no tab-icon overlay, so the wheel is a
// UIActivityIndicatorView added over the UITabBar, positioned
// from the Sources tab button's icon frame. The state driving
// it is unchanged from build 36: BruRefreshActivity ->
// BruSourceStore.isRefreshing (true while any refresh batch or
// single-row refresh runs, false only when all finish, error
// paths included). This file is presentation only.
//
// The geometry/tab-selection logic is pure Foundation so the
// host suite can test it (BruBootLagHostTest); the UIKit
// overlay below it is iOS-only. Visual placement itself is
// source proof + Devon's device check — the tab bar's private
// subview layout cannot be exercised on the Linux host.

import Foundation

// MARK: - Pure geometry + tab selection (host-tested)

enum BruTabSpinnerGeometry {
    /// BrewStore has five tabs (Today/Apps/Tweaks/Sources/
    /// Settings); Sources is the fourth.
    static let expectedTabCount = 5
    static let sourcesTabIndex = 3

    /// Badge-sized wheel: 16 pt across.
    static let spinnerDiameter: CGFloat = 16

    /// How far the wheel's centre sits inside the icon's
    /// top-right corner. A real badge overlaps the corner; the
    /// centre a couple of points inside keeps most of the
    /// wheel over the tab bar background (readable in light
    /// and dark) while still reading as attached to the icon.
    static let cornerInset: CGFloat = 2

    /// The wheel's frame in tab bar coordinates, from the
    /// Sources icon's frame in the same coordinates.
    static func spinnerFrame(iconFrame: CGRect) -> CGRect {
        let center = CGPoint(x: iconFrame.maxX - cornerInset,
                             y: iconFrame.minY + cornerInset)
        let d = spinnerDiameter
        return CGRect(x: center.x - d / 2, y: center.y - d / 2,
                      width: d, height: d)
    }

    /// Fallback icon frame when the button's image view cannot
    /// be found: tab icons are ~25 pt, centred horizontally in
    /// the button, near its top. Only used if the private
    /// hierarchy surprises us; the normal path reads the real
    /// image view's frame.
    static func fallbackIconFrame(buttonFrame: CGRect) -> CGRect {
        let side: CGFloat = 25
        return CGRect(x: buttonFrame.midX - side / 2,
                      y: buttonFrame.minY + 5,
                      width: side, height: side)
    }

    /// Pick the Sources button from candidate tab-button frames
    /// (any order). Returns the index into the frames sorted
    /// left-to-right, or nil when the candidates do not look
    /// like BrewStore's five-tab bar — the wheel then stays
    /// hidden rather than badging the wrong tab.
    ///
    /// Sanity checks: exactly the expected count, every frame
    /// has a real size, left edges strictly increase (no two
    /// buttons stacked on the same spot), and every frame
    /// intersects the tab bar's bounds.
    static func sourcesButtonIndex(buttonFrames: [CGRect],
                                   tabBarBounds: CGRect) -> Int? {
        guard buttonFrames.count == expectedTabCount else { return nil }
        let sorted = buttonFrames.sorted { $0.minX < $1.minX }
        for (index, frame) in sorted.enumerated() {
            // Strict overlap with the tab bar, spelled out:
            // CGRect.intersects counts edge-touching as
            // intersecting in swift-corelibs-foundation but not
            // on Apple platforms, and this check must mean the
            // same thing in the host suite and on device.
            let overlapsBar = frame.minX < tabBarBounds.maxX
                && frame.maxX > tabBarBounds.minX
                && frame.minY < tabBarBounds.maxY
                && frame.maxY > tabBarBounds.minY
            guard frame.width > 0, frame.height > 0,
                  overlapsBar else { return nil }
            if index > 0, frame.minX <= sorted[index - 1].minX {
                return nil
            }
        }
        return sourcesTabIndex
    }
}

// MARK: - UIKit overlay (iOS only)

#if os(iOS)
import SwiftUI
import UIKit

/// SwiftUI host for the tab-icon refresh wheel. Attach as a
/// background of the TabView; it renders nothing itself — it
/// finds the UITabBar in its hierarchy and keeps one activity
/// indicator pinned to the Sources icon's top-right corner
/// while `isRefreshing` is true.
struct BruTabRefreshSpinnerHost: UIViewRepresentable {
    var isRefreshing: Bool

    func makeCoordinator() -> BruTabRefreshSpinnerController {
        BruTabRefreshSpinnerController()
    }

    func makeUIView(context: Context) -> BruTabSpinnerHostView {
        let view = BruTabSpinnerHostView()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
        view.controller = context.coordinator
        return view
    }

    func updateUIView(_ view: BruTabSpinnerHostView, context: Context) {
        view.controller = context.coordinator
        context.coordinator.setRefreshing(isRefreshing, hostView: view)
    }

    static func dismantleUIView(_ view: BruTabSpinnerHostView,
                                coordinator: BruTabRefreshSpinnerController) {
        coordinator.detach()
    }
}

/// Invisible full-size view whose only job is to report layout
/// and window changes so the controller can (re)find the tab
/// bar and reposition the wheel (rotation, iPad resize, tab
/// bar rebuild).
final class BruTabSpinnerHostView: UIView {
    weak var controller: BruTabRefreshSpinnerController?

    override func layoutSubviews() {
        super.layoutSubviews()
        controller?.relayout(hostView: self)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        controller?.relayout(hostView: self)
    }
}

/// Owns the one wheel and keeps it on the Sources tab icon.
/// Every entry point (representable callbacks, layout, KVO on
/// tab bar bounds) fires on the main thread.
@MainActor
final class BruTabRefreshSpinnerController: NSObject {
    /// Marks our wheel inside the tab bar so a rebuilt
    /// controller can never leave a duplicate behind.
    private nonisolated static let spinnerTag = 0x4252_5350 // "BRSP"

    private let spinner: UIActivityIndicatorView = {
        let view = UIActivityIndicatorView(style: .medium)
        view.tag = BruTabRefreshSpinnerController.spinnerTag
        // Taps pass straight through to the tab button.
        view.isUserInteractionEnabled = false
        view.hidesWhenStopped = true
        // BrewStore orange (#FF6A00, the app tint): readable on
        // the tab bar material in light and dark, and it reads
        // as BrewStore's wheel rather than a system badge.
        view.color = UIColor(red: 1.0, green: 0.42, blue: 0.0, alpha: 1.0)
        // Decorative: refresh state is already conveyed in the
        // Sources list itself (per-row wheels, pull-to-refresh);
        // a separate VoiceOver stop between tabs would only
        // confuse tab navigation.
        view.isAccessibilityElement = false
        return view
    }()

    private var isRefreshing = false
    private weak var hostView: UIView?
    private weak var tabBar: UITabBar?
    private var tabBarBoundsObservation: NSKeyValueObservation?
    private var retryScheduled = false
    private var retriesLeft = 0

    func setRefreshing(_ refreshing: Bool, hostView: UIView) {
        isRefreshing = refreshing
        if refreshing {
            // Bounded retries cover the tab bar not being in
            // the hierarchy yet at early launch; layout/window
            // callbacks keep re-resolving after that.
            retriesLeft = 12
        }
        relayout(hostView: hostView)
    }

    /// Re-resolve the tab bar + Sources icon and put the wheel
    /// on the corner, or hide it. Safe to call on every layout
    /// pass: it re-checks identity each time, so a rebuilt tab
    /// bar is picked up and a vanished one never crashes.
    func relayout(hostView: UIView) {
        self.hostView = hostView
        guard isRefreshing else {
            spinner.stopAnimating()
            return
        }
        guard let tabBar = resolveTabBar(from: hostView),
              let iconFrame = sourcesIconFrame(in: tabBar) else {
            // Tab bar not found yet, or its buttons do not look
            // like the five-tab bar: stay hidden and retry
            // briefly while the refresh runs rather than
            // crashing or badging the wrong tab.
            spinner.stopAnimating()
            scheduleRetry()
            return
        }
        retriesLeft = 0
        attach(to: tabBar)
        position(iconFrame: iconFrame)
        if !spinner.isAnimating {
            spinner.startAnimating()
        }
    }

    func detach() {
        isRefreshing = false
        spinner.stopAnimating()
        spinner.removeFromSuperview()
        tabBarBoundsObservation?.invalidate()
        tabBarBoundsObservation = nil
        tabBar = nil
        hostView = nil
    }

    // MARK: - Finding the tab bar and the Sources icon

    private func resolveTabBar(from hostView: UIView) -> UITabBar? {
        // Fast path: the tab bar we already attached to, if it
        // is still in the same window as the host.
        if let tabBar, tabBar.superview != nil,
           tabBar.window === hostView.window {
            return tabBar
        }
        // Breadth-first search from the top of the host's own
        // hierarchy (its window). Confined to that hierarchy,
        // depth-limited, never crashes on a surprise layout.
        var root: UIView = hostView
        while let parent = root.superview {
            root = parent
        }
        var queue: [(view: UIView, depth: Int)] = [(root, 0)]
        var index = 0
        while index < queue.count {
            let (view, depth) = queue[index]
            index += 1
            if let tabBar = view as? UITabBar,
               tabBar.window === hostView.window {
                return tabBar
            }
            if depth < 14 {
                for subview in view.subviews {
                    queue.append((subview, depth + 1))
                }
            }
        }
        return nil
    }

    /// The Sources icon's frame in tab bar coordinates, or nil
    /// when the tab bar's buttons do not pass the sanity checks
    /// (see BruTabSpinnerGeometry.sourcesButtonIndex).
    private func sourcesIconFrame(in tabBar: UITabBar) -> CGRect? {
        // Tab buttons are UIControls (private UITabBarButton);
        // the bar's background/platter views are not. Our wheel
        // is a plain UIView, so it never counts as a button.
        let buttons = tabBar.subviews
            .filter { $0 is UIControl }
            .sorted { $0.frame.minX < $1.frame.minX }
        guard let index = BruTabSpinnerGeometry.sourcesButtonIndex(
                buttonFrames: buttons.map { $0.frame },
                tabBarBounds: tabBar.bounds),
              buttons.indices.contains(index) else {
            return nil
        }
        let button = buttons[index]
        if let iconView = findIconView(in: button) {
            return iconView.convert(iconView.bounds, to: tabBar)
        }
        return BruTabSpinnerGeometry.fallbackIconFrame(
            buttonFrame: button.frame)
    }

    /// The button's icon image view (private
    /// UITabBarSwappableImageView); the label is a UILabel.
    /// Largest image view wins if there are several.
    private func findIconView(in view: UIView) -> UIImageView? {
        var best: UIImageView?
        func walk(_ current: UIView, _ depth: Int) {
            guard depth <= 3 else { return }
            for subview in current.subviews {
                if let image = subview as? UIImageView,
                   image.bounds.width > 0, image.bounds.height > 0,
                   image.bounds.width > (best?.bounds.width ?? 0) {
                    best = image
                }
                walk(subview, depth + 1)
            }
        }
        walk(view, 0)
        return best
    }

    // MARK: - Attach + position

    private func attach(to tabBar: UITabBar) {
        if spinner.superview !== tabBar {
            // Exactly one overlay: clear any stale wheel a
            // previous controller instance left in this tab bar.
            for subview in tabBar.subviews
            where subview.tag == Self.spinnerTag && subview !== spinner {
                subview.removeFromSuperview()
            }
            spinner.removeFromSuperview()
            tabBar.addSubview(spinner)
        }
        tabBar.bringSubviewToFront(spinner)
        if self.tabBar !== tabBar {
            self.tabBar = tabBar
            tabBarBoundsObservation?.invalidate()
            // Reposition on tab bar resize (rotation, iPad size
            // changes) even if the host view's layout does not
            // fire. Bounds mutations arrive on the main thread
            // during layout, hence assumeIsolated.
            tabBarBoundsObservation = tabBar.observe(\.bounds) {
                [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let hostView = self.hostView else {
                        return
                    }
                    self.relayout(hostView: hostView)
                }
            }
        }
    }

    private func position(iconFrame: CGRect) {
        let visual = BruTabSpinnerGeometry.spinnerFrame(
            iconFrame: iconFrame)
        // The .medium indicator is 20 pt; scale it down to the
        // badge size. Centre is in tab bar coordinates and is
        // unaffected by the wheel's own transform.
        let scale = BruTabSpinnerGeometry.spinnerDiameter / 20
        spinner.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        spinner.center = CGPoint(x: visual.midX, y: visual.midY)
        spinner.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    private func scheduleRetry() {
        guard isRefreshing, retriesLeft > 0, !retryScheduled else {
            return
        }
        retryScheduled = true
        retriesLeft -= 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.retryScheduled = false
                guard self.isRefreshing, let hostView = self.hostView
                else { return }
                self.relayout(hostView: hostView)
            }
        }
    }
}
#endif
