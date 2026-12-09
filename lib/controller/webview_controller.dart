import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:file_picker/file_picker.dart';
import '../config/app_config.dart';

class WebViewerController extends GetxController {
  final String url;
  late final WebViewController webViewController;

  final RxInt loadingPercentage = 0.obs;
  final RxBool hasInternetConnection = true.obs;
  final RxBool isLoading = false.obs;
  final RxString currentUrl = ''.obs;
  final RxString currentTitle = ''.obs;
  final RxBool canGoBackHistory = false.obs;
  final RxBool canGoForwardHistory = false.obs;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  DateTime? _lastBackPressTime;

  WebViewerController(this.url);

  @override
  void onInit() {
    currentUrl.value = url;
    initializeWebView();
    _initConnectivityListener();
    super.onInit();
  }

  @override
  void onClose() {
    _connectivitySubscription?.cancel();
    super.onClose();
  }

  void initializeWebView() {
    late final PlatformWebViewControllerCreationParams params;
    if (WebViewPlatform.instance is WebKitWebViewPlatform) {
      params = WebKitWebViewControllerCreationParams(
        allowsInlineMediaPlayback: true,
      );
    } else if (WebViewPlatform.instance is AndroidWebViewController) {
      params = AndroidWebViewControllerCreationParams();
    } else {
      params = const PlatformWebViewControllerCreationParams();
    }

    final controller = WebViewController.fromPlatformCreationParams(params);

    controller
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..addJavaScriptChannel(
        'FlutterBridge',
        onMessageReceived: (JavaScriptMessage message) {
          Get.snackbar(
            AppConfig.appName,
            message.message,
            snackPosition: SnackPosition.BOTTOM,
            duration: const Duration(seconds: 3),
          );
        },
      )
      ..setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (NavigationRequest request) async {
          final targetUri = Uri.tryParse(request.url);
          final baseUri = Uri.tryParse(url);

          if (targetUri == null || baseUri == null) {
            return NavigationDecision.prevent;
          }

          final path = targetUri.path.toLowerCase();
          if (path.endsWith('.pdf') ||
              path.endsWith('.doc') ||
              path.endsWith('.docx') ||
              path.endsWith('.xls') ||
              path.endsWith('.xlsx') ||
              path.endsWith('.zip')) {
            await launchExternalUrl(request.url);
            return NavigationDecision.prevent;
          }

          if (AppConfig.isInternalUrl(targetUri, baseUri)) {
            return NavigationDecision.navigate;
          }

          await launchExternalUrl(request.url);
          return NavigationDecision.prevent;
        },
        onPageStarted: (startedUrl) {
          isLoading.value = true;
          hasInternetConnection.value = true;
          currentUrl.value = startedUrl;
        },
        onProgress: (progress) {
          loadingPercentage.value = progress;
          if (progress > 60) {
            _injectMobileAdaptation(controller);
          }
        },
        onPageFinished: (finishedUrl) async {
          isLoading.value = false;
          hasInternetConnection.value = true;
          loadingPercentage.value = 100;
          currentUrl.value = finishedUrl;

          final title = await controller.getTitle();
          if (title != null && title.isNotEmpty) {
            currentTitle.value = title;
          }

          await _injectMobileAdaptation(controller);
          await _updateHistoryState();
        },
        onWebResourceError: (error) {
          final isMainFrame = error.isForMainFrame ?? true;
          if (isMainFrame &&
              (error.errorType == WebResourceErrorType.hostLookup ||
                  error.errorType == WebResourceErrorType.connect ||
                  error.errorType == WebResourceErrorType.timeout)) {
            hasInternetConnection.value = false;
            loadingPercentage.value = 0;
            isLoading.value = false;
          }
        },
      ));

    if (controller.platform is WebKitWebViewController) {
      (controller.platform as WebKitWebViewController)
          .setAllowsBackForwardNavigationGestures(true);
    } else if (controller.platform is AndroidWebViewController) {
      final androidController =
          controller.platform as AndroidWebViewController;
      androidController.setMediaPlaybackRequiresUserGesture(false);

      androidController.setOnShowFileSelector((FileSelectorParams params) async {
        final result = await FilePicker.platform.pickFiles(
          allowMultiple: params.mode == FileSelectorMode.openMultiple,
        );
        if (result != null && result.files.isNotEmpty) {
          return result.files
              .where((f) => f.path != null)
              .map((f) => Uri.file(f.path!).toString())
              .toList();
        }
        return [];
      });
    }

    controller.loadRequest(Uri.parse(url));
    webViewController = controller;
  }

  Future<void> _injectMobileAdaptation(WebViewController controller) async {
    if (currentUrl.value.contains('gosuslugi.ru')) return;

    try {
      await controller.runJavaScript(r'''
(function() {
  var meta = document.querySelector('meta[name="viewport"]');
  if (!meta) {
    meta = document.createElement('meta');
    meta.name = 'viewport';
    document.head.appendChild(meta);
  }
  meta.setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes');

  var styleId = 'navigator-do-mobile-fix-v79';
  for (var v = 4; v <= 78; v++) {
    var old = document.getElementById('navigator-do-mobile-fix-v' + v);
    if (old) old.remove();
  }

  if (!document.getElementById(styleId)) {
    var style = document.createElement('style');
    style.id = styleId;
    style.textContent = [
      'html, body { max-width: 100vw !important; overflow-x: hidden !important; -webkit-text-size-adjust: 100% !important; margin: 0 !important; padding: 0 !important; }',
      '*, *::before, *::after { box-sizing: border-box !important; }',

      /* 1. Шапка и бургер-меню в правом верхнем углу */
      'header, nav, .header, .navbar, .nd-header-root { position: sticky !important; top: 0 !important; z-index: 999 !important; width: 100% !important; max-width: 100vw !important; padding: 4px 10px !important; min-height: 40px !important; height: auto !important; margin: 0 !important; left: 0 !important; right: 0 !important; transform: none !important; overflow: visible !important; display: block !important; }',
      'header.navbar > .container, .navbar.mainMenu > .container { position: relative !important; width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; display: block !important; }',
      'header.navbar .navbar-header, .nd-header-fixed { position: relative !important; width: 100% !important; min-height: 36px !important; padding-right: 42px !important; margin: 0 !important; display: flex !important; align-items: center !important; justify-content: flex-start !important; gap: 8px !important; }',
      'header img, nav img, .nd-header-root img { max-height: 24px !important; width: auto !important; flex-shrink: 0 !important; }',
      'header.navbar button.navbar-toggle.menu-btn, header .menu-btn, .nd-header-fixed button { position: absolute !important; top: 1px !important; right: 0 !important; left: auto !important; bottom: auto !important; transform: none !important; width: 34px !important; height: 34px !important; min-width: 34px !important; min-height: 34px !important; max-width: 34px !important; max-height: 34px !important; margin: 0 !important; padding: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; z-index: 1060 !important; }',
      'header.navbar .logo_menu_wrap, #bs-navbar-collapse-1 { position: static !important; width: 100% !important; margin: 0 !important; padding-top: 4px !important; }',
      '#bs-navbar-collapse-1.collapse:not(.in):not(.show) { display: none !important; }',
      '#bs-navbar-collapse-1.in, #bs-navbar-collapse-1.show { display: block !important; }',

      /* 2. Контейнеры и основная сетка */
      '.container, .container-fluid, .wrapper, .main-content, main, section { width: 100% !important; max-width: 100% !important; padding-left: 10px !important; padding-right: 10px !important; margin-left: 0 !important; margin-right: 0 !important; }',
      '.row { display: flex !important; flex-wrap: wrap !important; margin-left: 0 !important; margin-right: 0 !important; width: 100% !important; }',
      '[class*="col-"] { flex: 0 0 100% !important; max-width: 100% !important; width: 100% !important; padding-left: 0 !important; padding-right: 0 !important; float: none !important; }',

      /* 3. Таблицы и медиа */
      'img, video, iframe, svg { max-width: 100% !important; height: auto !important; }',
      'table { display: block !important; width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',

      /* 4. Модальное окно ГИС ЕЛК (#loginForm) */
      '#loginForm, body > #loginForm { position: fixed !important; top: 0 !important; left: 0 !important; right: 0 !important; bottom: 0 !important; width: 100vw !important; height: 100vh !important; background: rgba(15, 23, 42, 0.55) !important; z-index: 99999 !important; padding: 64px 12px 16px 12px !important; margin: 0 !important; overflow-y: auto !important; transform: none !important; }',
      '#loginForm.in, #loginForm.show, #loginForm.nd-modal-open { display: block !important; opacity: 1 !important; visibility: visible !important; }',
      '#loginForm:not(.in):not(.show):not(.nd-modal-open) { display: none !important; }',
      '#loginForm .modal-dialog { position: relative !important; top: auto !important; left: auto !important; right: auto !important; transform: none !important; width: 100% !important; max-width: 340px !important; margin: 0 auto !important; padding: 0 !important; }',
      '#loginForm .modal-content { position: relative !important; width: 100% !important; height: auto !important; min-height: 0 !important; padding: 16px 16px 20px 16px !important; border-radius: 14px !important; background: #ffffff !important; box-shadow: 0 10px 30px rgba(0,0,0,0.25) !important; display: flex !important; flex-direction: column !important; align-items: center !important; }',
      '#loginForm .modal-header { position: static !important; width: 100% !important; min-height: 36px !important; padding: 2px 34px 10px 34px !important; margin: 0 !important; background: #ffffff !important; border-bottom: 1px solid #e2e8f0 !important; display: flex !important; align-items: center !important; justify-content: center !important; }',
      '#loginForm .modal-header h2, #loginForm .modal-header .modal-title { white-space: nowrap !important; font-size: 19px !important; font-weight: 700 !important; line-height: 1.2 !important; margin: 0 auto !important; padding: 0 !important; text-align: center !important; color: #0f172a !important; }',
      '#loginForm button.close, #loginForm .close { position: absolute !important; top: 8px !important; right: 10px !important; left: auto !important; transform: none !important; width: 32px !important; height: 32px !important; min-width: 32px !important; min-height: 32px !important; font-size: 26px !important; line-height: 1 !important; color: #334155 !important; opacity: 1 !important; background: transparent !important; border: none !important; display: flex !important; align-items: center !important; justify-content: center !important; padding: 0 !important; margin: 0 !important; z-index: 50 !important; }',
      '#loginForm .modal-body { width: 100% !important; padding: 16px 0 4px 0 !important; margin: 0 !important; background: #ffffff !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; }',
      '#loginForm .modal-body > *, #loginForm .modal-body form, #loginForm .modal-body .form-group { width: 100% !important; padding: 0 !important; margin: 0 !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; float: none !important; }',
      '#loginForm .modal-body br, #loginForm .modal-footer { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
      '#loginForm #esia_login_link, #loginForm .black-blue-button { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; min-width: 220px !important; max-width: 100% !important; height: 42px !important; min-height: 42px !important; max-height: 42px !important; padding: 0 24px !important; margin: 0 auto !important; float: none !important; white-space: nowrap !important; font-size: 15px !important; font-weight: 600 !important; border-radius: 10px !important; text-align: center !important; }',

      /* 5. Страница Профиль (/org/profile) */
      '.profile-container h1 { font-size: 13px !important; line-height: 1.25 !important; font-weight: 700 !important; margin: 4px 0 8px 0 !important; }',
      '.profile-container .btn-top-links { display: flex !important; flex-direction: row !important; align-items: center !important; gap: 8px !important; width: 100% !important; margin: 4px 0 8px 0 !important; }',
      '.profile-container .btn-top-links > a, .profile-container .btn-top-links > button { flex: 1 1 0 !important; width: 48% !important; max-width: 50% !important; height: 32px !important; min-height: 32px !important; max-height: 32px !important; padding: 0 8px !important; margin: 0 !important; font-size: 12px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; border-radius: 6px !important; }',
      '.profile-container .org3 .panel, .org3.program_entry .panel { margin: 0 0 5px 0 !important; border-radius: 8px !important; overflow: hidden !important; }',
      '.profile-container .org3 .panel-heading, .org3.program_entry .panel-heading { display: flex !important; align-items: center !important; justify-content: space-between !important; min-height: 32px !important; height: 32px !important; max-height: 32px !important; padding: 0 10px !important; margin: 0 !important; font-size: 12.5px !important; font-weight: 600 !important; line-height: 1.15 !important; }',
      '.profile-container .org3 .panel-body, .org3.program_entry .panel-body { padding: 8px 10px !important; }',
      'dl.dl-horizontal.org2 { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; }',
      'dl.dl-horizontal.org2 h3 { font-size: 13px !important; font-weight: 700 !important; margin: 8px 0 4px 0 !important; padding-bottom: 2px !important; border-bottom: 1px solid #cbd5e1 !important; }',
      'dl.dl-horizontal.org2 dt { float: none !important; width: 100% !important; max-width: 100% !important; text-align: left !important; white-space: normal !important; overflow: visible !important; text-overflow: clip !important; font-size: 11.5px !important; font-weight: 600 !important; line-height: 1.25 !important; color: #64748b !important; margin: 6px 0 2px 0 !important; padding: 0 !important; }',
      'dl.dl-horizontal.org2 dd { float: none !important; width: 100% !important; max-width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; margin-bottom: 0 !important; padding: 0 0 6px 0 !important; border-bottom: 1px solid #f1f5f9 !important; font-size: 12.5px !important; line-height: 1.32 !important; color: #0f172a !important; text-align: left !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; }',
      'dl.dl-horizontal.org2 dd img { max-width: 100% !important; height: auto !important; border-radius: 6px !important; margin-top: 4px !important; }',
      'dl.dl-horizontal.org2 dt.nd-dt-inline { display: inline-block !important; width: auto !important; max-width: none !important; margin: 4px 6px 4px 0 !important; padding: 0 !important; vertical-align: baseline !important; }',
      'dl.dl-horizontal.org2 dd.nd-dd-inline { display: inline-block !important; width: auto !important; max-width: none !important; margin: 4px 0 !important; padding: 0 !important; border-bottom: none !important; vertical-align: baseline !important; }',
      'dl.dl-horizontal.org2 dd.nd-dd-inline::after { content: ""; display: block !important; width: 100% !important; border-bottom: 1px solid #f1f5f9 !important; padding-bottom: 4px !important; }'
    ].join('\n');
    document.head.appendChild(style);
  }

  function ndAddonV79() {
    var lf = document.getElementById('loginForm');
    if (lf) {
      if (lf.parentElement && lf.parentElement !== document.body) {
        document.body.appendChild(lf);
      }
      lf.querySelectorAll('.close, [data-dismiss="modal"]').forEach(function(btn) {
        if (btn.dataset.ndV79Close !== '1') {
          btn.dataset.ndV79Close = '1';
          btn.addEventListener('click', function(e) {
            e.preventDefault();
            lf.classList.remove('in', 'show', 'nd-modal-open');
            lf.style.display = 'none';
            document.querySelectorAll('.modal-backdrop').forEach(function(b) { b.remove(); });
          }, true);
        }
      });
      if (lf.dataset.ndV79Bg !== '1') {
        lf.dataset.ndV79Bg = '1';
        lf.addEventListener('click', function(e) {
          if (e.target === lf) {
            lf.classList.remove('in', 'show', 'nd-modal-open');
            lf.style.display = 'none';
            document.querySelectorAll('.modal-backdrop').forEach(function(b) { b.remove(); });
          }
        });
      }
    }

    document.querySelectorAll('a, button').forEach(function(el) {
      var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      var href = el.getAttribute('href') || '';
      var target = el.getAttribute('data-target') || '';
      if ((t === 'Войти' || href === '#loginForm' || target === '#loginForm') && el.closest('#loginForm') === null && el.dataset.ndV79Open !== '1') {
        el.dataset.ndV79Open = '1';
        el.addEventListener('click', function(e) {
          var m = document.getElementById('loginForm');
          if (m) {
            e.preventDefault();
            e.stopPropagation();
            if (m.parentElement !== document.body) document.body.appendChild(m);
            m.classList.remove('hide');
            m.classList.add('in', 'show', 'nd-modal-open');
            m.style.setProperty('display', 'block', 'important');
          }
        }, true);
      }
    });

    document.querySelectorAll('dl.dl-horizontal.org2 > dt').forEach(function(dt) {
      var dd = dt.nextElementSibling;
      if (dd === null || dd.tagName !== 'DD') return;
      var dtTxt = (dt.textContent || '').replace(/\s+/g, ' ').trim();
      var ddTxt = (dd.textContent || '').replace(/\s+/g, ' ').trim();
      var hasMedia = dd.querySelector('img, table, ul, ol');
      if (hasMedia === null && dtTxt.length <= 22 && ddTxt.length > 0 && ddTxt.length <= 24 && ddTxt.indexOf('\n') === -1) {
        dt.classList.add('nd-dt-inline');
        dd.classList.add('nd-dd-inline');
      } else {
        dt.classList.remove('nd-dt-inline');
        dd.classList.remove('nd-dd-inline');
      }
    });
  }

  ndAddonV79();
  setTimeout(ndAddonV79, 450);
  setTimeout(ndAddonV79, 1300);
})();
''');
    } catch (e) {
      debugPrint('Mobile adaptation error: $e');
    }
  }

  void _initConnectivityListener() {
    _connectivitySubscription = Connectivity()
        .onConnectivityChanged
        .listen((List<ConnectivityResult> results) {
      final connected = results.any((r) => r != ConnectivityResult.none);
      if (connected && !hasInternetConnection.value) {
        hasInternetConnection.value = true;
        reloadPage();
      } else if (!connected) {
        hasInternetConnection.value = false;
      }
    });
  }

  Future<void> _updateHistoryState() async {
    canGoBackHistory.value = await webViewController.canGoBack();
    canGoForwardHistory.value = await webViewController.canGoForward();
  }

  Future<bool> canGoBack() async {
    final result = await webViewController.canGoBack();
    canGoBackHistory.value = result;
    return result;
  }

  Future<void> reloadPage() async {
    hasInternetConnection.value = true;
    await webViewController.reload();
  }

  Future<void> pullToRefresh() async {
    await reloadPage();
  }

  Future<void> retryConnection() async {
    await reloadPage();
  }

  Future<void> goBack() async {
    if (await webViewController.canGoBack()) {
      await webViewController.goBack();
      await _updateHistoryState();
    }
  }

  Future<void> goForward() async {
    if (await webViewController.canGoForward()) {
      await webViewController.goForward();
      await _updateHistoryState();
    }
  }

  Future<void> copyCurrentUrl() async {
    final target = currentUrl.value.isNotEmpty ? currentUrl.value : url;
    await Clipboard.setData(ClipboardData(text: target));
    Get.snackbar(
      AppConfig.appName,
      'Ссылка скопирована',
      snackPosition: SnackPosition.BOTTOM,
      duration: const Duration(seconds: 2),
    );
  }

  Future<void> openInExternalBrowser() async {
    final target = currentUrl.value.isNotEmpty ? currentUrl.value : url;
    await launchExternalUrl(target);
  }

  Future<void> shareCurrentUrl() async {
    final shareTarget =
        currentUrl.value.isNotEmpty ? currentUrl.value : url;
    await Share.share(shareTarget);
  }

  Future<void> launchExternalUrl(String targetUrl) async {
    final uri = Uri.tryParse(targetUrl);
    if (uri != null && await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  bool handleExitPress() {
    final now = DateTime.now();
    if (_lastBackPressTime == null ||
        now.difference(_lastBackPressTime!) > const Duration(seconds: 2)) {
      _lastBackPressTime = now;
      Get.snackbar(
        AppConfig.appName,
        'Нажмите «Назад» ещё раз для выхода',
        snackPosition: SnackPosition.BOTTOM,
        duration: const Duration(seconds: 2),
      );
      return false;
    }
    return true;
  }

  Future<bool> handleWillPop() async {
    if (await canGoBack()) {
      await goBack();
      return false;
    }
    return handleExitPress();
  }
}
