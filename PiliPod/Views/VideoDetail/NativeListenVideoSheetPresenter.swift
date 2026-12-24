import SwiftUI

#if canImport(UIKit)
    import UIKit

    /// Presents the listen-video detail full screen so one SwiftUI background can
    /// cover the status-bar area while UIKit supplies an interactive dismissal.
    struct NativeListenVideoSheetPresenter<SheetContent: View>: UIViewControllerRepresentable {
        @Binding var isPresented: Bool
        var onDismiss: () -> Void = {}
        @ViewBuilder let content: () -> SheetContent

        func makeCoordinator() -> Coordinator {
            Coordinator(isPresented: $isPresented, onDismiss: onDismiss)
        }

        func makeUIViewController(context _: Context) -> PresenterViewController {
            PresenterViewController()
        }

        func updateUIViewController(_ presenter: PresenterViewController, context: Context) {
            let rootView = AnyView(content().ignoresSafeArea())

            if isPresented {
                presenter.presentIfNeeded(rootView: rootView, coordinator: context.coordinator)
            } else {
                presenter.dismissIfNeeded(onDismiss: onDismiss)
            }
        }

        final class Coordinator: NSObject, UIViewControllerTransitioningDelegate,
            UIAdaptivePresentationControllerDelegate
        {
            private let isPresented: Binding<Bool>
            private let onDismiss: () -> Void

            init(isPresented: Binding<Bool>, onDismiss: @escaping () -> Void) {
                self.isPresented = isPresented
                self.onDismiss = onDismiss
            }

            func presentationControllerDidDismiss(_: UIPresentationController) {
                isPresented.wrappedValue = false
                onDismiss()
            }

            func presentationController(
                forPresented presented: UIViewController,
                presenting: UIViewController?,
                source: UIViewController
            ) -> UIPresentationController? {
                let controller = ListenVideoPresentationController(
                    presentedViewController: presented,
                    presenting: presenting ?? source
                )
                controller.delegate = self
                return controller
            }

            func animationController(
                forPresented _: UIViewController,
                presenting _: UIViewController,
                source _: UIViewController
            ) -> (any UIViewControllerAnimatedTransitioning)? {
                ListenVideoSlideAnimator(isPresenting: true)
            }

            func animationController(forDismissed _: UIViewController)
                -> (any UIViewControllerAnimatedTransitioning)?
            {
                ListenVideoSlideAnimator(isPresenting: false)
            }
        }

        final class PresenterViewController: UIViewController {
            private var sheetController: ListenVideoHostingController?

            func presentIfNeeded(rootView: AnyView, coordinator: Coordinator) {
                if let sheetController {
                    sheetController.rootView = rootView
                    return
                }

                guard viewIfLoaded?.window != nil else {
                    DispatchQueue.main.async { [weak self] in
                        self?.presentIfNeeded(rootView: rootView, coordinator: coordinator)
                    }
                    return
                }

                let controller = ListenVideoHostingController(rootView: rootView)
                controller.modalPresentationStyle = .custom
                controller.modalPresentationCapturesStatusBarAppearance = true
                controller.transitioningDelegate = coordinator

                present(controller, animated: true)
                sheetController = controller
            }

            func dismissIfNeeded(onDismiss: @escaping () -> Void) {
                guard let sheetController, !sheetController.isBeingDismissed else { return }
                sheetController.dismiss(animated: true) { [weak self] in
                    self?.sheetController = nil
                    onDismiss()
                }
            }
        }
    }

    private final class ListenVideoHostingController: UIHostingController<AnyView> {
        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.isOpaque = false
        }

        override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

        override var prefersStatusBarHidden: Bool { false }
    }

    private final class ListenVideoPresentationController: UIPresentationController {
        override var frameOfPresentedViewInContainerView: CGRect {
            containerView?.bounds ?? .zero
        }

        override func presentationTransitionWillBegin() {
            presentedView?.frame = frameOfPresentedViewInContainerView
        }

        override func containerViewWillLayoutSubviews() {
            presentedView?.frame = frameOfPresentedViewInContainerView
        }
    }

    private final class ListenVideoSlideAnimator: NSObject, UIViewControllerAnimatedTransitioning {
        private let isPresenting: Bool

        init(isPresenting: Bool) {
            self.isPresenting = isPresenting
        }

        func transitionDuration(using _: (any UIViewControllerContextTransitioning)?)
            -> TimeInterval
        {
            0.38
        }

        func animateTransition(using context: any UIViewControllerContextTransitioning) {
            let container = context.containerView
            let duration = transitionDuration(using: context)

            if isPresenting {
                guard let toView = context.view(forKey: .to) else {
                    context.completeTransition(false)
                    return
                }
                toView.frame = context.finalFrame(for: context.viewController(forKey: .to)!)
                toView.transform = CGAffineTransform(translationX: 0, y: container.bounds.height)
                container.addSubview(toView)

                UIView.animate(
                    withDuration: duration,
                    delay: 0,
                    usingSpringWithDamping: 0.9,
                    initialSpringVelocity: 0.2,
                    options: [.curveEaseOut]
                ) {
                    toView.transform = .identity
                } completion: { _ in
                    context.completeTransition(!context.transitionWasCancelled)
                }
            } else {
                guard let fromView = context.view(forKey: .from) else {
                    context.completeTransition(false)
                    return
                }
                UIView.animate(withDuration: duration, delay: 0, options: [.curveEaseOut]) {
                    fromView.transform = CGAffineTransform(
                        translationX: 0,
                        y: container.bounds.height
                    )
                } completion: { _ in
                    fromView.transform = .identity
                    context.completeTransition(!context.transitionWasCancelled)
                }
            }
        }
    }
#else
    struct NativeListenVideoSheetPresenter<SheetContent: View>: View {
        @Binding var isPresented: Bool
        var onDismiss: () -> Void = {}
        @ViewBuilder let content: () -> SheetContent

        var body: some View {
            EmptyView()
        }
    }
#endif

#if DEBUG
    #Preview {
        @Previewable @State var presented = true
        Button("听视频") { presented = true }
            .background {
                NativeListenVideoSheetPresenter(isPresented: $presented) {
                    ListenVideoPlayerSheet(
                        player: PlaybackSession(), coverURL: URL(string: PreviewSamples.cover),
                        title: PreviewSamples.titles[0], artist: PreviewSamples.author,
                        segments: PreviewSamples.segments,
                        onDismiss: { presented = false }, onTogglePlayPause: {}, onSeek: { _ in }
                    )
                }
            }
    }
#endif
