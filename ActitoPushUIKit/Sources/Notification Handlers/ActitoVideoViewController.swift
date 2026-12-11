//
// Copyright (c) 2025 Actito. All rights reserved.
//

import ActitoKit
import UIKit
import WebKit

public class ActitoVideoViewController: ActitoBaseNotificationViewController {
    private var webView: WKWebView!

    override public func viewDidLoad() {
        super.viewDidLoad()

        setupWebView()
        setupContent()
    }

    override public func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)

        guard isBeingClosed else {
            webView.pauseAllMediaPlayback()
            return
        }

        // NOTE: Loading a blank view to prevent the videos from continuing
        // playing after dismissing the view controller.
        webView.load(URLRequest(url: URL(string: "about:blank")!))
    }

    private func setupWebView() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []

        // View setup.
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.bounces = false
        webView.navigationDelegate = self
        webView.uiDelegate = self

        view.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            webView.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
        ])

        // Clear cache.
        WKWebsiteDataStore.default().removeData(ofTypes: [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache],
                                                modifiedSince: Date(timeIntervalSince1970: 0),
                                                completionHandler: {})
    }

    private func setupContent() {
        guard let content = notification.content.first, let data = content.data as? String else {
            DispatchQueue.main.async {
                Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didFailToPresentNotification: self.notification)
            }

            return
        }

        switch content.type {
        case "re.notifica.content.YouTube":
            initialNavigation = renderYouTubeVideo(data)

        case "re.notifica.content.Vimeo":
            initialNavigation = renderVimeoVideo(data)

        case "re.notifica.content.HTML5Video":
            initialNavigation = renderHtml5Video(data)

        default:
            DispatchQueue.main.async {
                Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didFailToPresentNotification: self.notification)
            }
        }
    }

    private func renderYouTubeVideo(_ videoId: String) -> WKNavigation? {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="viewport" content="initial-scale=1, maximum-scale=1">
          <style>
            body {
              margin: 0;
            }

            #player {
              width: 100vw;
              height: 100vh;
            }
          </style>
        </head>
        <body>
          <iframe src="https://www.youtube-nocookie.com/embed/\(videoId)?enablejsapi=1"
                  id="player"
                  frameborder="0"
                  webkitallowfullscreen
                  mozallowfullscreen
                  allowfullscreen></iframe>

          <script type="text/javascript">
            var tag = document.createElement('script');
            tag.src = 'https://www.youtube.com/iframe_api';

            var firstScriptTag = document.getElementsByTagName('script')[0];
            firstScriptTag.parentNode.insertBefore(tag, firstScriptTag);

            var player;
            function onYouTubeIframeAPIReady() {
              player = new YT.Player('player', {
                events: {
                  'onReady': onPlayerReady,
                }
              });
            }

            function onPlayerReady(event) {
              event.target.playVideo();
            }
          </script>
        </body>
        </html>
        """

        if let bundleId = Bundle.main.bundleIdentifier, let referrerUrl = URL(string: "https://\(bundleId)".lowercased()) {
            return webView.loadHTMLString(html, baseURL: referrerUrl)
        } else {
            return webView.loadHTMLString(html, baseURL: nil)
        }
    }

    private func renderVimeoVideo(_ videoId: String) -> WKNavigation? {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="viewport" content="initial-scale=1, maximum-scale=1">
          <style>
            body {
              margin: 0;
            }

            #player {
              width: 100vw;
              height: 100vh;
            }
          </style>
        </head>
        <body>
          <iframe src="https://player.vimeo.com/video/\(videoId)?autoplay=1"
                  id="player"
                  frameborder="0"
                  webkitallowfullscreen
                  mozallowfullscreen
                  allowfullscreen
          ></iframe>
        </body>
        </html>
        """

        return webView.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
    }

    private func renderHtml5Video(_ videoSource: String) -> WKNavigation? {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="viewport" content="initial-scale=1, maximum-scale=1">
          <style>
            body {
              margin: 0;
            }

            #player {
              width: 100vw;
              height: 100vh;
            }
          </style>
        </head>
        <body>
          <video id="player" autoplay controls preload>
            <source src="\(videoSource)" type="video/mp4">
          </video>
        </body>
        </html>
        """

        return webView.loadHTMLString(html, baseURL: Bundle.main.resourceURL)
    }
}

extension ActitoVideoViewController: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        if
            let url = navigationAction.request.url,
            let scheme = url.scheme,
            Actito.shared.options!.urlSchemes.contains(scheme)
        {
            DispatchQueue.main.async {
                Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didClickURL: url, in: self.notification)
            }

            return .cancel
        } else {
            return .allow
        }
    }

    public func webView(_: WKWebView, didFinish navigation: WKNavigation!) {
        guard consumeInitialNavigation(navigation) else { return }

        Task { @MainActor in
            Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didPresentNotification: self.notification)
        }
    }

    public func webView(_: WKWebView, didFail navigation: WKNavigation!, withError _: Error) {
        guard consumeInitialNavigation(navigation) else { return }

        Task { @MainActor in
            Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didFailToPresentNotification: self.notification)
        }
    }

    public func webView(_: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError _: Error) {
        guard consumeInitialNavigation(navigation) else { return }

        DispatchQueue.main.async {
            Actito.shared.pushUI().delegate?.actito(Actito.shared.pushUI(), didFailToPresentNotification: self.notification)
        }
    }
}

extension ActitoVideoViewController: ActitoNotificationPresenter {
    internal func present(in controller: UIViewController) {
        controller.presentOrPush(self)
    }
}
