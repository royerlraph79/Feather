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
		VStack(spacing: 12) {
			DownloadItemView(
				download: download,
				usesCompactLayout: usesCompactLayout,
				queuedCount: queuedCount
			)
			.id(ObjectIdentifier(download))

			if !usesCompactLayout, queuedCount > 0 {
				HStack {
					Spacer()
					Text(verbatim: "+\(queuedCount)")
						.font(.caption)
						.foregroundColor(.secondary)
						.padding(.vertical, 4)
				}
			}
		}
	}
}

struct DownloadHeaderView: View {
	@Environment(\.accessibilityReduceMotion) private var reduceMotion
	@Environment(\.dynamicTypeSize) private var dynamicTypeSize
	@ObservedObject var downloadManager: DownloadManager
	@State private var displayedDownload: Download?
	@State private var headerHeight: CGFloat = 0
	@State private var visibleHeight: CGFloat = 0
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
				DownloadHeaderContent(
					download: displayedDownload,
					usesCompactLayout: usesCompactLayout,
					queuedCount: max(0, downloads.count - 1)
				)
				.padding(.horizontal, usesCompactLayout ? 20 : 24)
				.padding(.vertical, usesCompactLayout ? 4 : 12)
				.frame(maxWidth: .infinity, minHeight: usesCompactLayout ? 44 : nil)
				.modifier(DownloadHeaderSurface())
				.padding(.horizontal, 20)
				.fixedSize(horizontal: false, vertical: true)
				.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
					headerHeight = height
					guard !downloadManager.manualDownloads.isEmpty else { return }
					withAnimation(reduceMotion ? nil : .smooth) { visibleHeight = height }
				}
			}
		}
		.modifier(DownloadHeaderReveal(height: visibleHeight, statusBarInset: $statusBarInset))
		// Anchor to the window's status bar, independent of the extra navigation inset.
		.padding(.top, max(statusBarInset - 6, 0))
		.ignoresSafeArea(.container, edges: .top)
		.onChange(of: downloads.first.map(ObjectIdentifier.init), initial: true) { _, _ in
			if let first = downloads.first {
				displayedDownload = first
				// A new download can reverse a dismissal without changing the measured height.
				withAnimation(reduceMotion ? nil : .smooth) { visibleHeight = headerHeight }
			} else if let departing = displayedDownload {
				// Keep the complete row and its glass alive until both have left the screen.
				withAnimation(reduceMotion ? nil : .smooth, completionCriteria: .removed) {
					visibleHeight = 0
				} completion: {
					guard displayedDownload === departing, downloadManager.manualDownloads.isEmpty else { return }
					displayedDownload = nil
					headerHeight = 0
				}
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

/// Slide the intact capsule through the space below the status bar. The navigation
/// inset follows the same animated height, including when the slide reverses.
private struct DownloadHeaderReveal: ViewModifier, Animatable {
	var height: CGFloat
	@Binding var statusBarInset: CGFloat

	var animatableData: CGFloat {
		get { height }
		set { height = newValue }
	}

	func body(content: Content) -> some View {
		let inset = max(0, height)
		content
			.frame(height: inset, alignment: .bottom)
			.clipped()
			.background {
				RootSafeAreaTopInset(inset: inset, statusBarInset: $statusBarInset)
					.frame(width: 0, height: 0)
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
private struct RootSafeAreaTopInset: UIViewRepresentable {
	let inset: CGFloat
	@Binding var statusBarInset: CGFloat

	func makeUIView(context: Context) -> UIView {
		let view = UIView()
		view.isUserInteractionEnabled = false
		return view
	}

	func updateUIView(_ uiView: UIView, context: Context) {
		let inset = self.inset
		DispatchQueue.main.async {
			guard let window = uiView.window else { return }

			// The window's own inset, which additionalSafeAreaInsets does not
			// touch, so it stays the true status bar height and gives the header
			// something stable to sit against.
			let top = window.safeAreaInsets.top
			if abs(statusBarInset - top) > 0.5 {
				statusBarInset = top
			}

			guard let root = window.rootViewController else { return }
			guard root.additionalSafeAreaInsets.top != inset else { return }
			root.additionalSafeAreaInsets.top = inset
		}
	}
}


private struct DownloadHeaderSurface: ViewModifier {
	@ViewBuilder
	func body(content: Content) -> some View {
		if #available(iOS 26, *) {
			content.background {
				SystemGlassBackdrop()
			}
		} else {
			content.background(.regularMaterial, in: Capsule())
		}
	}
}

@available(iOS 26, *)
private struct SystemGlassBackdrop: UIViewRepresentable {
	func makeUIView(context: Context) -> UIVisualEffectView {
		let glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
		glass.cornerConfiguration = .capsule()
		glass.isUserInteractionEnabled = false
		return glass
	}

	func updateUIView(_ uiView: UIVisualEffectView, context: Context) {}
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

		VStack(alignment: .leading, spacing: 4) {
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
				filename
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
