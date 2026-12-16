//
//  DownloadHeaderView.swift
//  Feather
//
//  Created by samara on 16.05.2025.
//

import SwiftUI
import UIKit
import Combine
import NimbleExtensions

struct DownloadHeaderContent: View {
	let download: Download
	let usesCompactLayout: Bool
	let queuedCount: Int

	var body: some View {
		DownloadItemView(
			download: download,
			usesCompactLayout: usesCompactLayout,
			queuedCount: queuedCount
		)
		.id(ObjectIdentifier(download))
	}
}

struct DownloadHeaderView: View {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@ObservedObject var downloadManager: DownloadManager
	@State private var displayedDownload: Download?
	@State private var statusBarInset: CGFloat = 0

	private var usesCompactLayout: Bool {
		if #available(iOS 26, *) {
			return !dynamicTypeSize.isAccessibilitySize
		}
		return false
	}

	var body: some View {
		let downloads = downloadManager.manualDownloads
		ZStack {
			if let displayedDownload {
				RootSafeAreaTopInset(
					isPresented: !downloads.isEmpty,
					reduceMotion: reduceMotion,
					statusBarInset: $statusBarInset,
					onDismiss: {
						guard self.displayedDownload === displayedDownload, downloadManager.manualDownloads.isEmpty else { return }
						self.displayedDownload = nil
					}
				) {
					DownloadHeaderContent(
						download: displayedDownload,
						usesCompactLayout: usesCompactLayout,
						queuedCount: max(0, downloads.count - 1)
					)
					.padding(.horizontal, 24)
					.padding(.vertical, usesCompactLayout ? 4 : 12)
					// Match the floating tab bar, allowing larger text to expand the capsule.
					.frame(maxWidth: .infinity, minHeight: usesCompactLayout ? 62 : nil)
					.modifier(DownloadHeaderSurface())
					.padding(.horizontal, 20)
					.fixedSize(horizontal: false, vertical: true)
					.dynamicTypeSize(dynamicTypeSize)
				}
				.fixedSize(horizontal: false, vertical: true)
			}
		}
		.allowsHitTesting(false)
		// Anchor to the window's status bar, independent of the extra navigation inset.
		.padding(.top, max(statusBarInset - 6, 0))
		.ignoresSafeArea(.container, edges: .top)
		.onChange(of: downloads.first.map(ObjectIdentifier.init), initial: true) { _, _ in
			// Retain the complete departing row until UIKit finishes the slide.
			if let first = downloads.first {
				displayedDownload = first
			}
		}
	}
}

extension View {
	/// Keeps scrolling content behind the header and navigation controls below it.
	func downloadHeaderInset() -> some View {
		overlay(alignment: .top) {
			DownloadHeaderView(downloadManager: DownloadManager.shared)
		}
	}
}

/// Adds to the root view controller's top safe area.
///
/// `safeAreaInset`/`safeAreaBar` are not usable here: they adjust the SwiftUI
/// safe area for their own children, but the navigation bar positions against
/// the window's, so it never moves and the header ends up on top of it.
/// `additionalSafeAreaInsets` changes the UIKit safe area the bar actually
/// reads, which is what lets the bar drop below the header.
private struct RootSafeAreaTopInset<Content: View>: UIViewControllerRepresentable {
	let isPresented: Bool
	let reduceMotion: Bool
	@Binding var statusBarInset: CGFloat
	let onDismiss: () -> Void
	@ViewBuilder let content: () -> Content

	final class ClipController: UIViewController {
		let banner: UIHostingController<Content>
		var target: CGFloat?
		var update: ((ClipController) -> Void)?
		private var updateQueued = false

		init(content: Content) {
			banner = UIHostingController(rootView: content)
			super.init(nibName: nil, bundle: nil)
			// The window inset already positions the capsule. It must not increase its measured height.
			banner.safeAreaRegions = []
		}

		required init?(coder: NSCoder) { nil }

		override func viewDidLoad() {
			super.viewDidLoad()
			view.clipsToBounds = true
			view.isUserInteractionEnabled = false
			addChild(banner)
			banner.view.backgroundColor = .clear
			banner.view.isHidden = true
			banner.view.frame = view.bounds
			banner.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
			view.addSubview(banner.view)
			banner.didMove(toParent: self)
		}

		override func viewIsAppearing(_ animated: Bool) {
			super.viewIsAppearing(animated)
			scheduleUpdate()
		}

		override func viewDidLayoutSubviews() {
			super.viewDidLayoutSubviews()
			scheduleUpdate()
		}

		// SwiftUI can configure the overlay before it has a window while an alert closes.
		// Apply the latest state after attachment and layout, outside the current layout pass.
		func scheduleUpdate() {
			guard !updateQueued else { return }
			updateQueued = true
			DispatchQueue.main.async { [weak self] in
				guard let self else { return }
				updateQueued = false
				update?(self)
			}
		}
	}

	func makeUIViewController(context: Context) -> ClipController {
		ClipController(content: content())
	}

	func sizeThatFits(_ proposal: ProposedViewSize, uiViewController: ClipController, context: Context) -> CGSize? {
		guard let width = proposal.width else { return nil }
		return uiViewController.banner.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
	}

	private func navigation(in controller: UIViewController) -> UINavigationController? {
		if let navigation = controller as? UINavigationController { return navigation }
		if let tabs = controller as? UITabBarController, let selected = tabs.selectedViewController {
			return navigation(in: selected)
		}
		for child in controller.children where child.viewIfLoaded?.window != nil {
			if let match = navigation(in: child) { return match }
		}
		return nil
	}

	func updateUIViewController(_ controller: ClipController, context: Context) {
		if isPresented { controller.banner.rootView = content() }
		controller.update = applyInset
		controller.scheduleUpdate()
	}

	private func applyInset(to controller: ClipController) {
		guard let window = controller.viewIfLoaded?.window, let root = window.rootViewController else { return }
		let top = window.safeAreaInsets.top
		if abs(statusBarInset - top) > 0.5 {
			statusBarInset = top
		}
		let height = controller.view.bounds.height
		guard height > 0 else {
			if !isPresented { onDismiss() }
			return
		}
		let inset = isPresented ? height : 0
		guard controller.target != inset else { return }
		if controller.target == nil {
			controller.banner.view.transform = CGAffineTransform(translationX: 0, y: -height)
			controller.banner.view.isHidden = false
		}
		controller.target = inset

		// Commit one destination so UIKit can animate the bar and scroll view together.
		root.view.layoutIfNeeded()
		let nav = navigation(in: root)
		let changes = {
			controller.banner.view.transform = CGAffineTransform(translationX: 0, y: inset - height)
			root.additionalSafeAreaInsets.top = inset
			root.view.layoutIfNeeded()
			nav?.view.setNeedsLayout()
			nav?.view.layoutIfNeeded()
		}
		let complete = {
			if !isPresented, controller.target == 0 { onDismiss() }
		}
		if reduceMotion {
			UIView.performWithoutAnimation(changes)
			complete()
			return
		}

		// Ask for high refresh only during the slide. The link never drives layout.
		var endHighRefresh: (() -> Void)?
		#if !targetEnvironment(macCatalyst)
		if #available(iOS 18, *), let scene = window.windowScene, scene.screen.maximumFramesPerSecond >= 120 {
			let link = UIUpdateLink(windowScene: scene)
			link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
			link.isEnabled = true
			endHighRefresh = { link.isEnabled = false }
		}
		#endif
		UIView.animate(
			withDuration: 0.36, delay: 0,
			options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseInOut],
			animations: changes
		) { _ in
			endHighRefresh?()
			complete()
		}
	}
}


private struct DownloadHeaderSurface: ViewModifier {
	@Environment(\.colorScheme) private var colorScheme
	@Environment(\.accessibilityReduceTransparency) private var reduceTransparency

	@ViewBuilder
	func body(content: Content) -> some View {
		if #available(iOS 26, *) {
			if reduceTransparency {
				content.glassEffect(.regular, in: .capsule)
			} else {
				let ink: Color = colorScheme == .dark ? .white : .black
				content
					.foregroundStyle(ink, ink.opacity(0.85))
					.glassEffect(.clear, in: .capsule)
					.background(Color(uiColor: .systemBackground).opacity(0.3), in: .capsule)
			}
		} else {
			content.background(.regularMaterial, in: Capsule())
		}
	}
}

struct DownloadItemView: View {
	let download: Download
	let usesCompactLayout: Bool
	let queuedCount: Int
	@State private var progress: Double = 0
	@State private var bytesDownloaded: Int64 = 0
	@State private var totalBytes: Int64 = 0
	@State private var unpackageProgress: Double = 0
	
	var body: some View {
		let filename = Text(download.fileName)
			.font(.subheadline)
			.lineLimit(1)
		let progressBar = ProgressView(value: overallProgress)
			.progressViewStyle(.linear)
		let percentage = Text(verbatim: "\(Int(overallProgress * 100))%")
			.contentTransition(.numericText())

		VStack(alignment: .leading, spacing: usesCompactLayout ? 6 : 4) {
			if usesCompactLayout {
				HStack(alignment: .firstTextBaseline, spacing: 8) {
					filename
					Spacer(minLength: 0)
					HStack(spacing: 8) {
						percentage.monospacedDigit()
						if queuedCount > 0 {
							Text(verbatim: "+\(queuedCount)")
						}
					}
					.font(.caption)
					.foregroundStyle(.secondary)
					.fixedSize()
				}

				HStack(spacing: 8) {
					progressBar.frame(minWidth: 44)
					if totalBytes > 0 {
						transferSize
							.font(.caption)
							.foregroundStyle(.secondary)
							.lineLimit(1)
					}
				}
			} else {
				// A separate count row would resize the whole Library when the queue advances.
				HStack(alignment: .firstTextBaseline, spacing: 8) {
					filename
					Spacer(minLength: 0)
					if queuedCount > 0 {
						Text(verbatim: "+\(queuedCount)")
							.font(.caption)
							.foregroundStyle(.secondary)
							.fixedSize()
					}
				}
				progressBar
				HStack {
					percentage
					Spacer()
					if totalBytes > 0 {
						transferSize
					}
				}
				.font(.caption)
				.foregroundColor(.secondary)
			}
		}
		.padding(.vertical, usesCompactLayout ? 0 : 4)
		.onReceive(download.$progress) { self.progress = $0 }
		.onReceive(download.$bytesDownloaded) { self.bytesDownloaded = $0 }
		.onReceive(download.$totalBytes) { self.totalBytes = $0 }
		.onReceive(download.$unpackageProgress) { self.unpackageProgress = $0 }
	}

	private var transferSize: some View {
		Text(verbatim: "\(bytesDownloaded.formattedByteCount) / \(totalBytes.formattedByteCount)")
			.contentTransition(.numericText())
	}
	
	private var overallProgress: Double {
		download.onlyArchiving
			? unpackageProgress
			: (0.3 * unpackageProgress) + (0.7 * progress)
	}
}
