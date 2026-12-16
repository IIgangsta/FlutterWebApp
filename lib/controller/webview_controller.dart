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
  DateTime? _lastInjectTime;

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
          if (message.message == 'LOGOUT') {
            WebViewCookieManager().clearCookies();
            return;
          }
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

          if (targetUri.path.toLowerCase().contains('logout') || targetUri.path.toLowerCase().contains('signout')) {
            await WebViewCookieManager().clearCookies();
            controller.loadRequest(Uri.parse(url));
            return NavigationDecision.prevent;
          }

          if (AppConfig.isInternalUrl(targetUri, baseUri)) {
            return NavigationDecision.navigate;
          }

          final host = targetUri.host.toLowerCase();
          if (host == 'gosuslugi.ru' ||
              host.endsWith('.gosuslugi.ru') ||
              host.contains('esia') || host.contains('elk') || host.contains('oauth') || host.contains('sso')) {
            return NavigationDecision.navigate;
          }

          await launchExternalUrl(request.url);
          return NavigationDecision.prevent;
        },
        onPageStarted: (startedUrl) {
          if (startedUrl.toLowerCase().contains('logout') || startedUrl.toLowerCase().contains('signout')) {
            WebViewCookieManager().clearCookies();
          }
          isLoading.value = true;
          hasInternetConnection.value = true;
          currentUrl.value = startedUrl;
        },
        onProgress: (progress) {
          loadingPercentage.value = progress;
          if (progress >= 20) {
            final now = DateTime.now();
            if (_lastInjectTime == null ||
                now.difference(_lastInjectTime!).inMilliseconds > 400) {
              _lastInjectTime = now;
              _injectMobileAdaptation(controller);
            }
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
    if (currentUrl.value.contains('gosuslugi.ru')) {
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

  if (!document.getElementById('gosuslugi-mobile-fix')) {
    var style = document.createElement('style');
    style.id = 'gosuslugi-mobile-fix';
    style.textContent = [
      'html, body { max-width: 100vw !important; overflow-x: hidden !important; -webkit-text-size-adjust: 100% !important; }',
      '*, *::before, *::after { box-sizing: border-box !important; }',
      'body { padding: 4px 10px !important; }',
      '[class*="form"] > div, form > div, [class*="field"], [class*="row"], [class*="group"], [class*="link"], [class*="action"], [class*="footer"], [class*="bottom"] { margin-top: 4px !important; margin-bottom: 4px !important; padding-top: 2px !important; padding-bottom: 2px !important; }',
      'br { display: none !important; }',
      'main, .container, .auth-container, [class*="layout"], [class*="card"], [class*="form"] { max-width: 100% !important; }',
      '.nd-esia-hide-promo { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
      'input[type="text"], input[type="password"], input[type="tel"], input[type="email"], input:not([type="checkbox"]):not([type="radio"]):not([type="hidden"]) { height: 42px !important; min-height: 42px !important; padding-top: 8px !important; padding-bottom: 8px !important; font-size: 16px !important; max-width: 100% !important; }',
      'button, [type="submit"] { max-width: 100% !important; margin-top: 8px !important; margin-bottom: 8px !important; }',
      '[class*="form"] > div, form > div { margin-bottom: 10px !important; }',
      '[class*="card"] { padding-bottom: 14px !important; margin-bottom: 10px !important; }'
    ].join('\n');
    (document.head || document.documentElement).appendChild(style);
  }

  function hideEsiaPromo() {
    var nodes = document.querySelectorAll('div, section, aside, article, a');
    for (var i = 0; i < nodes.length; i++) {
      var el = nodes[i];
      if (el.classList && el.classList.contains('nd-esia-hide-promo')) continue;
      var txt = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (txt.indexOf('Куда ещё можно войти') !== -1 && txt.length < 180) {
        var box = el.closest('[class*="card"], [class*="banner"], [class*="info"], [class*="block"], section, aside') || el;
        if (box && box.tagName !== 'BODY' && box.tagName !== 'MAIN') {
          box.classList.add('nd-esia-hide-promo');
        }
      }
    }
  }

  hideEsiaPromo();
  if (!window.__esiaObserver) {
    window.__esiaObserver = new MutationObserver(hideEsiaPromo);
    window.__esiaObserver.observe(document.documentElement, { childList: true, subtree: true });
  }
})();
''');
      } catch (_) {}
      return;
    }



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

  function fixOrgSuggest() {
    var nodes = document.querySelectorAll('div, ul, section');
    for (var i = 0; i < nodes.length; i++) {
      var el = nodes[i];
      if (el.classList && el.classList.contains('nd-org-suggest-box')) continue;
      var txt = (el.textContent || '').trim();
      if (txt.indexOf('Возможно, Вы ищете организацию') !== -1 && txt.length < 1500) {
        var box = el.closest('[class*="dropdown"], [class*="suggest"], [class*="popup"], [class*="list"], [class*="result"], div') || el;
        if (box && box.tagName !== 'BODY' && box.tagName !== 'MAIN' && box.tagName !== 'FORM') {
          box.classList.add('nd-org-suggest-box');
        }
      }
    }
  }
  function adaptTeacherProgramsPage() {
    var p = window.location.pathname.toLowerCase();
    var tbl = document.getElementById('ajax_dt');
    if (p.indexOf('/programs/index') !== -1 && tbl && (tbl.textContent || '').indexOf('Код программы') !== -1) {
      document.body.classList.add('nd-teacher-programs-page');
      if (!tbl.parentElement.classList.contains('nd-teacher-dt-scroll') && !tbl.closest('.table-responsive, .dataTables_scrollBody')) {
        var wrap = document.createElement('div');
        wrap.className = 'nd-teacher-dt-scroll';
        tbl.parentNode.insertBefore(wrap, tbl);
        wrap.appendChild(tbl);
      }
      var anc = (tbl.closest('.nd-teacher-dt-scroll, .table-responsive, .dataTables_scrollBody') || tbl).parentElement;
      while (anc && anc !== document.body && anc !== document.documentElement) {
        anc.classList.add('nd-tp-unclip');
        anc = anc.parentElement;
      }
    } else {
      document.body.classList.remove('nd-teacher-programs-page');
    }
  }
  adaptTeacherProgramsPage();
  if (!window.__ndTeacherProgObserver) {
    window.__ndTeacherProgObserver = new MutationObserver(adaptTeacherProgramsPage);
    window.__ndTeacherProgObserver.observe(document.body || document.documentElement, { childList: true, subtree: true });
  }

    fixOrgSuggest();
  if (!window.__ndOrgObserver) {
    window.__ndOrgObserver = new MutationObserver(fixOrgSuggest);
    window.__ndOrgObserver.observe(document.body || document.documentElement, { childList: true, subtree: true });
  }

  if (!window.__ndLogoutHooked) {
    window.__ndLogoutHooked = true;
    document.addEventListener('click', function(e) {
      var el = e.target && e.target.closest ? e.target.closest('a, button, [role="button"], li') : null;
      if (!el) return;
      var href = (el.getAttribute('href') || '').toLowerCase();
      var txt = (el.textContent || '').trim().toLowerCase();
      if (href.indexOf('logout') !== -1 || txt === 'выйти' || txt === 'выход') {
        try { localStorage.clear(); sessionStorage.clear(); } catch(_) {}
        if (window.FlutterBridge && window.FlutterBridge.postMessage) {
          window.FlutterBridge.postMessage('LOGOUT');
        }
      }
    }, true);
  }

  var styleId = 'navigator-do-mobile-fix-v55';
  for (var v = 4; v <= 54; v++) {
    var old = document.getElementById('navigator-do-mobile-fix-v' + v);
    if (old) old.remove();
  }

  if (true) {
    var style = document.createElement('style');
    style.id = styleId;
    style.textContent = [
      'html, body { max-width: 100vw !important; overflow-x: hidden !important; -webkit-text-size-adjust: 100% !important; margin: 0 !important; padding: 0 !important; }',
      '*, *::before, *::after { box-sizing: border-box !important; }',

      /* 1. Шапка */
      'header, nav, .header, .navbar, .nd-header-root { position: sticky !important; top: 0 !important; z-index: 999 !important; width: 100% !important; max-width: 100vw !important; padding: 3px 10px !important; min-height: 36px !important; height: auto !important; max-height: none !important; margin: 0 !important; left: 0 !important; right: 0 !important; transform: none !important; overflow: visible !important; display: flex !important; align-items: center !important; }',
      'header > *:not(.nd-lk-modal-card):not(.nd-lk-modal-fixed-layer), nav > *:not(.nd-lk-modal-card):not(.nd-lk-modal-fixed-layer), .nd-header-root > *:not(.nd-lk-modal-card):not(.nd-lk-modal-fixed-layer) { max-width: 100% !important; min-height: 0 !important; height: auto !important; margin: 0 !important; padding: 0 !important; top: 0 !important; left: 0 !important; transform: none !important; }',
      'header img, nav img, .nd-header-root img { max-height: 22px !important; width: auto !important; flex-shrink: 0 !important; }',
      '.nd-header-fixed { display: flex !important; align-items: center !important; justify-content: space-between !important; flex-wrap: nowrap !important; width: 100% !important; min-height: 0 !important; height: auto !important; padding: 0 !important; margin: 0 !important; gap: 8px !important; }',
      '.nd-header-title-wrap { position: static !important; transform: none !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; width: auto !important; max-width: calc(100vw - 64px) !important; flex: 1 1 auto !important; text-align: left !important; display: flex !important; flex-direction: column !important; justify-content: center !important; }',
      '.nd-header-title-wrap * { position: static !important; transform: none !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; font-size: 9px !important; line-height: 1.12 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; text-align: left !important; }',

      'header button, nav button, .nd-header-root button, .nd-header-fixed button, .navbar-toggler, [class*="burger"], [class*="menu-btn"], [class*="hamburger"] { min-width: 34px !important; min-height: 34px !important; width: 34px !important; height: 34px !important; padding: 4px !important; margin: 0 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; flex-shrink: 0 !important; }',
      'header button svg, nav button svg, .nd-header-root button svg, .nd-header-fixed button svg, .navbar-toggler svg, header button img, nav button img, .nd-header-root button img, .nd-header-fixed button img { width: 22px !important; height: 22px !important; max-width: 22px !important; max-height: 22px !important; }',
      'header button span, nav button span, .nd-header-root button span, .nd-header-fixed button span, header button i, nav button i, .nd-header-root button i, .nd-header-fixed button i { transform: scale(1.35) !important; font-size: 20px !important; }',

      /* 2. Скрытие лишних блоков */
      '.nd-hidden-dirs, .nd-hidden-block { display: none !important; height: 0 !important; min-height: 0 !important; margin: 0 !important; padding: 0 !important; }',

/* 3. Компактные обёртки */
'#app, #root, #__nuxt, #__next, main, .v-main, .v-main__wrap, section, .section, .container, .container-fluid, .wrapper, .nd-compact-section { min-height: 0 !important; height: auto !important; }',
'#app > div, main, .v-main, .v-main__wrap, .v-application--wrap { padding-top: 0 !important; padding-bottom: 0 !important; margin-top: 0 !important; margin-bottom: 0 !important; }',
'main > div, .v-main__wrap > div, section, .section, .nd-compact-section { padding-top: 2px !important; padding-bottom: 2px !important; margin-top: 0 !important; margin-bottom: 4px !important; row-gap: 4px !important; }',
'header + *, nav + *, .nd-header-root + * { margin-top: 0 !important; padding-top: 0 !important; }',
/* 4. Поиск */
'.nd-home-flex-col { display: flex !important; flex-direction: column !important; width: 100% !important; padding-top: 0 !important; margin-top: 0 !important; }',
'.nd-search-top-order { order: -10 !important; }',
'.nd-search-hero-box { order: -10 !important; padding: 12px 12px !important; margin-top: 10px !important; margin-bottom: 6px !important; min-height: 0 !important; height: auto !important; border-radius: 14px !important; display: flex !important; flex-direction: column !important; gap: 10px !important; width: 100% !important; }',
'.nd-search-hero-box * { min-height: 0 !important; }',
'.nd-search-inner-grid { display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; gap: 8px !important; width: 100% !important; margin: 0 !important; padding: 0 !important; }',
'.nd-search-input-cell { grid-column: 1 / -1 !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; }',
'.nd-search-hero-box .v-input, .nd-search-hero-box .v-input__control, .nd-search-hero-box .v-input__slot, .nd-search-hero-box .v-text-field__slot { min-height: 38px !important; height: 38px !important; max-height: 38px !important; width: 100% !important; margin: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; }',
'.nd-search-hero-box .v-text-field__details { display: none !important; }',
'.nd-search-hero-box input, input.nd-search-input-field { height: 38px !important; min-height: 38px !important; max-height: 38px !important; font-size: 11.5px !important; line-height: 38px !important; padding: 0 34px 0 12px !important; border-radius: 10px !important; margin: 0 !important; width: 100% !important; max-width: 100% !important; text-overflow: ellipsis !important; }',
'.nd-search-hero-box input::placeholder, input.nd-search-input-field::placeholder { font-size: 11px !important; opacity: 0.85 !important; }',
'.nd-search-hero-box svg, .nd-search-hero-box img { max-width: 18px !important; max-height: 18px !important; }',
'.nd-search-btns-row { grid-column: 1 / -1 !important; display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; gap: 8px !important; width: 100% !important; margin: 0 !important; padding: 0 !important; }',
'.nd-search-btns-row > *, .nd-search-btn-item { width: 100% !important; max-width: 100% !important; min-width: 0 !important; height: 36px !important; min-height: 36px !important; max-height: 36px !important; padding: 4px 8px !important; margin: 0 !important; border-radius: 10px !important; font-size: 12px !important; line-height: 1.15 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; gap: 6px !important; }',
'.nd-search-btns-row *, .nd-search-btn-item * { font-size: 12px !important; line-height: 1.15 !important; margin: 0 !important; padding: 0 !important; }',
'.nd-search-btns-row svg, .nd-search-btns-row img, .nd-search-btn-item svg, .nd-search-btn-item img { width: 15px !important; height: 15px !important; max-width: 15px !important; max-height: 15px !important; }',
/* 5. Первый ряд карточек на главной */
'.nd-grid-3 { display: grid !important; visibility: visible !important; opacity: 1 !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 7px !important; width: 100% !important; height: auto !important; margin-top: 0 !important; margin-bottom: 6px !important; }',
'.nd-grid-3 > * { width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; padding: 12px 6px !important; min-height: 112px !important; height: auto !important; border-radius: 12px !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; gap: 8px !important; text-align: center !important; }',
'.nd-grid-3 * { font-size: 10px !important; font-weight: 400 !important; line-height: 1.18 !important; word-break: normal !important; overflow-wrap: break-word !important; hyphens: auto !important; margin: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; }',
'.nd-grid-3 > * img, .nd-grid-3 > * svg { max-width: 18px !important; max-height: 18px !important; margin-top: 2px !important; }',
/* 6. Второй ряд карточек: Сертификаты */
'.nd-grid-3-certs { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 7px !important; width: 100% !important; margin-top: 0 !important; margin-bottom: 6px !important; }',
'.nd-grid-3-certs > * { width: 100% !important; max-width: 100% !important; min-width: 0 !important; flex: none !important; margin: 0 !important; padding: 10px 6px 5px 7px !important; min-height: 114px !important; height: auto !important; border-radius: 12px !important; display: flex !important; flex-direction: column !important; justify-content: space-between !important; align-items: stretch !important; gap: 4px !important; overflow: hidden !important; position: relative !important; background-position: right 5px bottom 5px !important; background-size: 52px auto !important; background-repeat: no-repeat !important; }',
'.nd-grid-3-certs > * > a, .nd-grid-3-certs > * > div { width: 100% !important; height: auto !important; min-height: 98px !important; margin: 0 !important; padding: 0 !important; display: flex !important; flex-direction: column !important; justify-content: space-between !important; align-items: stretch !important; gap: 4px !important; position: static !important; background-position: right bottom !important; background-size: 52px auto !important; background-repeat: no-repeat !important; }',
'.nd-grid-3-certs .nd-cert-text { position: relative !important; z-index: 3 !important; font-size: 10px !important; line-height: 1.18 !important; font-weight: 400 !important; text-align: left !important; margin: 0 !important; padding: 0 !important; width: 100% !important; max-width: 100% !important; word-break: normal !important; overflow-wrap: break-word !important; order: -1 !important; }',
'.nd-grid-3-certs .nd-cert-icons-row { display: flex !important; flex-direction: row !important; align-items: center !important; justify-content: flex-end !important; gap: 5px !important; width: 100% !important; min-height: 52px !important; margin-top: auto !important; position: static !important; z-index: 1 !important; }',
'.nd-grid-3-certs img, .nd-grid-3-certs svg { position: static !important; inset: auto !important; top: auto !important; left: auto !important; right: auto !important; bottom: auto !important; transform: none !important; max-width: 52px !important; max-height: 52px !important; width: 52px !important; height: 52px !important; object-fit: contain !important; margin: 0 !important; flex-shrink: 1 !important; }',
/* 7. Внутренние страницы */
'.nd-breadcrumb-row { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; gap: 4px !important; width: 100% !important; max-width: 100% !important; padding: 6px 10px !important; margin: 4px 0 !important; overflow: hidden !important; }',
'.nd-breadcrumb-row * { font-size: 10.5px !important; line-height: 1.15 !important; margin: 0 !important; padding: 0 !important; white-space: nowrap !important; overflow: hidden !important; text-overflow: ellipsis !important; min-width: 0 !important; }',
'.nd-page-fullwidth-wrap { display: block !important; width: 100% !important; max-width: 100vw !important; min-width: 0 !important; padding-left: 6px !important; padding-right: 6px !important; margin-left: 0 !important; margin-right: 0 !important; overflow-x: hidden !important; }',
'.nd-page-title-fit { font-size: 16px !important; line-height: 1.25 !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; padding: 4px 2px !important; margin: 4px 0 6px 0 !important; text-align: left !important; }',
'.nd-article-card, .nd-cert-doc-card { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 4px 0 8px 0 !important; padding: 12px 14px !important; overflow-x: hidden !important; text-align: left !important; background-image: none !important; }',
'.nd-cert-doc-card::before, .nd-cert-doc-card::after, .nd-cert-doc-card *::before, .nd-cert-doc-card *::after { display: none !important; content: none !important; background-image: none !important; }',
'.nd-cert-doc-card img, .nd-cert-doc-card svg, .nd-cert-doc-card .v-image, .nd-cert-doc-card .v-responsive, .nd-cert-doc-card i { display: none !important; width: 0 !important; height: 0 !important; opacity: 0 !important; }',
'.nd-article-card *, .nd-cert-doc-card * { max-width: 100% !important; min-width: 0 !important; width: auto !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; background-image: none !important; }',
'.nd-cert-doc-card h1, .nd-cert-doc-card h2, .nd-cert-doc-card h3 { font-size: 15px !important; line-height: 1.25 !important; margin-bottom: 6px !important; text-align: left !important; }',
'.nd-cert-doc-card p, .nd-cert-doc-card div, .nd-cert-doc-card span, .nd-cert-doc-card li { font-size: 11.5px !important; line-height: 1.38 !important; text-align: left !important; }',
'.nd-article-card p, .nd-article-card div, .nd-article-card span, .nd-article-card li { font-size: 12.5px !important; line-height: 1.4 !important; text-align: left !important; }',
'.nd-article-card img, .nd-article-card video, .nd-article-card iframe { width: 100% !important; max-width: 100% !important; height: auto !important; max-height: 240px !important; object-fit: contain !important; }',
'.nd-article-meta-row { display: flex !important; flex-direction: row !important; flex-wrap: wrap !important; justify-content: space-between !important; align-items: center !important; gap: 4px !important; width: 100% !important; max-width: 100% !important; font-size: 11px !important; margin-bottom: 6px !important; }',
/* Таблицы */
'.dataTables_wrapper, .table-responsive, table { display: block !important; width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
'table th, table td { white-space: nowrap !important; word-break: normal !important; overflow-wrap: normal !important; padding: 8px 10px !important; font-size: 13px !important; }',
'button, .btn, a.btn, [role="button"] { max-width: 100% !important; white-space: normal !important; height: auto !important; font-size: 13px !important; }',
/* Кнопка "Наверх" */
'.nd-scroll-top-btn, .nd-scroll-top-btn button, .nd-scroll-top-btn a { width: 36px !important; height: 36px !important; min-width: 36px !important; min-height: 36px !important; max-width: 36px !important; max-height: 36px !important; border-radius: 50% !important; padding: 0 !important; margin: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; box-shadow: 0 3px 10px rgba(0, 0, 0, 0.28) !important; overflow: hidden !important; }',
'.nd-scroll-top-btn svg, .nd-scroll-top-btn img { width: 16px !important; height: 16px !important; max-width: 16px !important; max-height: 16px !important; }',
'input:not([type="checkbox"]):not([type="radio"]), select, textarea { max-width: 100% !important; font-size: 16px !important; }',
/* 8. Подвал */
'footer, .footer, .nd-footer-root { position: static !important; padding-top: 6px !important; padding-bottom: 8px !important; margin-top: 4px !important; margin-bottom: 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-title-box { padding: 5px 8px !important; margin: 0 0 3px 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-title-box * { line-height: 1.08 !important; margin-top: 0 !important; margin-bottom: 1px !important; padding-top: 0 !important; padding-bottom: 0 !important; font-size: 9.5px !important; }',
'.nd-footer-title-box img { max-height: 22px !important; width: auto !important; }',
'.nd-footer-bottom-row { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: space-between !important; gap: 4px !important; width: 100% !important; padding: 5px 6px !important; margin: 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-bottom-row > * { flex: 1 1 0 !important; min-width: 0 !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; text-align: center !important; }',
'.nd-footer-bottom-row * { font-size: 7.5px !important; line-height: 1.1 !important; margin: 0 !important; padding: 0 !important; white-space: normal !important; word-break: break-word !important; }',
'.nd-footer-bottom-row svg, .nd-footer-bottom-row img { max-width: 10px !important; max-height: 10px !important; display: inline-block !important; vertical-align: middle !important; }',
/* 9. Модальное окно "Личный кабинет / Вход через ГИС ЕЛК" */
'.nd-lk-modal-card { transform: translateY(48px) !important; margin-top: 48px !important; max-width: calc(100vw - 24px) !important; width: calc(100vw - 24px) !important; height: auto !important; min-height: 0 !important; padding: 14px 14px 18px 14px !important; z-index: 1005 !important; display: flex !important; flex-direction: column !important; align-items: center !important; }',
'.nd-lk-modal-card * { position: static !important; top: auto !important; bottom: auto !important; left: auto !important; right: auto !important; transform: none !important; }',
'.nd-lk-modal-card *:not(.nd-lk-modal-btn-center):not(.nd-lk-modal-btn-center *) { height: auto !important; min-height: 0 !important; max-height: none !important; margin-top: 0 !important; margin-bottom: 0 !important; padding-top: 2px !important; padding-bottom: 2px !important; flex: none !important; }',
'.nd-lk-modal-btn-center { position: static !important; top: auto !important; bottom: auto !important; left: auto !important; right: auto !important; transform: none !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; white-space: nowrap !important; width: auto !important; max-width: 90% !important; min-width: 210px !important; height: 42px !important; min-height: 42px !important; max-height: 42px !important; padding: 0 24px !important; margin: 16px auto 4px auto !important; font-size: 15px !important; }',
'.nd-lk-modal-btn-center * { white-space: nowrap !important; font-size: 15px !important; }',
/* 10. Страница "Вход в систему" */
'.nd-oo-login-parent-reset { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; padding: 0 !important; margin: 0 !important; min-height: 0 !important; height: auto !important; flex: none !important; }',
'.nd-oo-login-card { display: block !important; width: 86% !important; max-width: 86% !important; min-width: 0 !important; margin: 6px auto 10px auto !important; padding: 18px 16px !important; text-align: left !important; }',
'.nd-oo-login-card *:not(input):not(.nd-oo-login-submit-btn):not(.nd-oo-login-submit-btn *) { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; flex: none !important; padding-left: 0 !important; padding-right: 0 !important; margin-left: 0 !important; margin-right: 0 !important; text-align: left !important; }',
'.nd-oo-login-card h1, .nd-oo-login-card h2, .nd-oo-login-card h3, .nd-oo-login-card h4 { white-space: nowrap !important; font-size: 18px !important; margin-bottom: 10px !important; }',
'.nd-oo-login-card input { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 100% !important; height: 40px !important; padding: 0 12px !important; margin: 0 !important; box-sizing: border-box !important; }',
'.nd-oo-login-card .nd-oo-login-submit-btn { display: flex !important; align-items: center !important; justify-content: center !important; width: 78% !important; max-width: 78% !important; min-width: 78% !important; height: 42px !important; min-height: 42px !important; max-height: 42px !important; padding: 0 20px !important; margin: 22px auto 0 auto !important; font-size: 18px !important; font-weight: 600 !important; line-height: 1.2 !important; text-align: center !important; }',
'.nd-oo-login-card .nd-oo-login-submit-btn * { display: inline !important; width: auto !important; font-size: 18px !important; font-weight: 600 !important; line-height: 1.2 !important; text-align: center !important; }',
'.v-dialog, .v-dialog > .v-card, [role="dialog"] { position: relative !important; height: auto !important; min-height: 0 !important; max-height: none !important; overflow: visible !important; }',
'.nd-lk-modal-card { position: relative !important; height: auto !important; min-height: 0 !important; padding: 14px 16px 20px 16px !important; }',
'.nd-lk-modal-title-row { display: flex !important; align-items: center !important; justify-content: center !important; width: 100% !important; padding: 2px 36px 8px 36px !important; margin: 0 !important; }',
'.nd-lk-modal-title-row * { white-space: nowrap !important; font-size: 20px !important; line-height: 1.2 !important; text-align: center !important; margin: 0 !important; }',
'.nd-lk-modal-close-btn { position: absolute !important; top: 8px !important; right: 10px !important; width: 34px !important; height: 34px !important; min-width: 34px !important; min-height: 34px !important; display: flex !important; align-items: center !important; justify-content: center !important; font-size: 26px !important; line-height: 1 !important; padding: 0 !important; margin: 0 !important; z-index: 30 !important; }',
'.nd-lk-modal-btn-wrap { position: static !important; bottom: auto !important; transform: none !important; margin: 14px 0 0 0 !important; padding: 0 !important; width: 100% !important; display: flex !important; justify-content: center !important; }',
'.nd-oo-login-card { display: block !important; width: 88% !important; max-width: 88% !important; margin: 18px auto 14px auto !important; padding: 18px 16px !important; border-radius: 12px !important; box-shadow: 0 2px 10px rgba(0,0,0,0.08) !important; border: 1px solid #e2e8f0 !important; }',
'.nd-oo-login-card > div, .nd-oo-login-card form, .nd-oo-login-card .v-form, .nd-oo-login-card .row, .nd-oo-login-card [class*="col-"] { padding-left: 0 !important; padding-right: 0 !important; margin-left: 0 !important; margin-right: 0 !important; width: 100% !important; max-width: 100% !important; }',
'.nd-oo-login-card input:not([type="submit"]):not([type="button"]) { width: 100% !important; min-width: 100% !important; height: 42px !important; padding: 0 12px !important; margin-bottom: 14px !important; }',
'.nd-oo-login-card .nd-oo-login-submit-btn { display: flex !important; align-items: center !important; justify-content: center !important; width: 78% !important; min-width: 78% !important; max-width: 78% !important; height: 34px !important; min-height: 34px !important; max-height: 34px !important; margin: 22px auto 4px auto !important; padding: 0 20px !important; font-size: 19px !important; font-weight: 600 !important; text-align: center !important; border-radius: 10px !important; }',
'.nd-oo-login-card .nd-oo-login-submit-btn * { display: inline-block !important; width: auto !important; font-size: 19px !important; font-weight: 600 !important; text-align: center !important; margin: 0 auto !important; }',
'.nd-lk-modal-btn-center { margin: 16px auto 0 auto !important; float: none !important; align-self: center !important; }',
'.nd-oo-login-card button, .nd-oo-login-card input[type="submit"], .nd-oo-login-card input[type="button"], .nd-oo-login-card .v-btn { display: flex !important; align-items: center !important; justify-content: center !important; width: 78% !important; min-width: 78% !important; max-width: 78% !important; height: 34px !important; min-height: 34px !important; max-height: 34px !important; margin: 20px auto 0 auto !important; padding: 0 20px !important; font-size: 19px !important; font-weight: 600 !important; text-align: center !important; border-radius: 10px !important; }',
'.nd-oo-login-card button *, .nd-oo-login-card .v-btn * { display: inline-block !important; width: auto !important; text-align: center !important; margin: 0 auto !important; font-size: 19px !important; font-weight: 600 !important; }',
'header, nav, .header, .navbar, .nd-header-root, .v-app-bar, .v-toolbar { position: sticky !important; top: 0 !important; height: auto !important; min-height: 38px !important; max-height: none !important; padding: 4px 10px !important; margin: 0 !important; overflow: visible !important; display: flex !important; align-items: center !important; }',
'header *, nav *, .nd-header-root *, .v-app-bar *, .v-toolbar * { margin-top: 0 !important; margin-bottom: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; top: auto !important; }',
'header, nav, .header, .navbar, .nd-header-root, .v-app-bar, .v-toolbar, .v-toolbar__content { height: auto !important; min-height: 0 !important; max-height: none !important; padding-top: 4px !important; padding-bottom: 4px !important; margin-top: 0 !important; margin-bottom: 0 !important; }',
'.nd-mobile-nav-list { display: flex !important; flex-direction: column !important; align-items: stretch !important; width: 100% !important; gap: 6px !important; padding: 8px 4px !important; margin: 0 !important; }',
'.nd-mobile-nav-list > a, .nd-mobile-nav-list > div, .nd-mobile-nav-list > li { display: block !important; width: 100% !important; text-align: left !important; padding: 8px 12px !important; margin: 0 !important; font-size: 15px !important; border-bottom: 1px solid #eef2f6 !important; }',
'.nd-mobile-login-menu { display: flex !important; flex-direction: column !important; align-items: stretch !important; width: 100% !important; gap: 6px !important; margin-bottom: 6px !important; }',
'.nd-mobile-login-menu > * { width: 100% !important; max-width: 100% !important; margin: 0 !important; text-align: center !important; justify-content: center !important; }',
'.nd-header-fixed { height: 38px !important; min-height: 38px !important; max-height: 38px !important; padding: 0 !important; margin: 0 !important; align-items: center !important; }',
'.nd-header-root, header, nav, .navbar { height: auto !important; min-height: 0 !important; max-height: none !important; padding: 4px 10px !important; margin: 0 !important; }',
'.nd-header-root > div:not(.nd-header-fixed):not(.nd-mobile-nav-list):not(.in):not(.show) { min-height: 0 !important; height: auto !important; padding-top: 0 !important; padding-bottom: 0 !important; }',
'.nd-unused-collapse-rule {}',
'#loginForm .modal-dialog { margin: 56px auto 0 auto !important; width: calc(100vw - 24px) !important; max-width: calc(100vw - 24px) !important; transform: none !important; }',
'#loginForm .modal-content { position: relative !important; height: auto !important; min-height: 0 !important; padding: 16px 16px 20px 16px !important; border-radius: 12px !important; display: flex !important; flex-direction: column !important; align-items: center !important; }',
'#loginForm .modal-header { width: 100% !important; padding: 2px 32px 10px 32px !important; display: flex !important; align-items: center !important; justify-content: center !important; border-bottom: 1px solid #e5e7eb !important; position: static !important; }',
'#loginForm .modal-header h1, #loginForm .modal-header h2, #loginForm .modal-header h3, #loginForm .modal-header h4, #loginForm .modal-header .modal-title { white-space: nowrap !important; font-size: 20px !important; line-height: 1.2 !important; margin: 0 auto !important; text-align: center !important; }',
'#loginForm button.close, #loginForm .close { position: absolute !important; top: 8px !important; right: 12px !important; width: 34px !important; height: 34px !important; font-size: 28px !important; line-height: 1 !important; color: #333 !important; opacity: 0.85 !important; display: flex !important; align-items: center !important; justify-content: center !important; padding: 0 !important; margin: 0 !important; z-index: 30 !important; }',
'#loginForm .modal-body, #loginForm .modal-footer { width: 100% !important; padding: 14px 0 0 0 !important; margin: 0 !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; border: none !important; position: static !important; }',
'#loginForm .modal-body > *, #loginForm .modal-footer > * { width: 100% !important; display: flex !important; justify-content: center !important; align-items: center !important; margin-left: auto !important; margin-right: auto !important; text-align: center !important; }',
'#loginForm a, #loginForm .btn, #loginForm button:not(.close) { margin: 0 auto !important; float: none !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; white-space: nowrap !important; height: 42px !important; padding: 0 24px !important; font-size: 15px !important; }',
'header, nav, .header, .navbar, .nd-header-root, .v-app-bar, .v-toolbar { position: relative !important; top: auto !important; height: auto !important; min-height: 40px !important; max-height: none !important; background: #ffffff !important; padding: 4px 10px !important; margin: 0 0 6px 0 !important; }',
'.nd-header-fixed { height: auto !important; min-height: 32px !important; max-height: none !important; }',
'.modal.hide:not(.in):not(.show), .modal[aria-hidden="true"]:not(.in):not(.show) { display: none !important; }',
'.nd-lk-docs-box { width: 100% !important; max-width: 100% !important; margin: 6px 0 8px 0 !important; padding: 12px 14px !important; border-radius: 12px !important; }',
'.nd-lk-docs-box a, .nd-lk-docs-box p, .nd-lk-docs-box div { font-size: 12px !important; line-height: 1.35 !important; word-break: break-word !important; overflow-wrap: break-word !important; white-space: normal !important; }',
'.nd-grid-3 > * { justify-content: flex-start !important; padding-top: 16px !important; }',
'header button, nav button, .nd-header-root button, .navbar-toggler, [class*="burger"], [class*="menu-btn"], [class*="hamburger"] { position: relative !important; z-index: 1050 !important; pointer-events: auto !important; cursor: pointer !important; }',
'.card-header, .v-expansion-panel-header, [data-toggle="collapse"] { display: flex !important; align-items: center !important; justify-content: space-between !important; gap: 8px !important; padding-right: 12px !important; white-space: normal !important; line-height: 1.25 !important; }',
'.nd-lk-docs-box.nd-docs-collapsed { max-height: 44px !important; overflow: hidden !important; position: relative !important; cursor: pointer !important; }',
'.nd-docs-toggle-bar { display: flex !important; align-items: center !important; justify-content: space-between !important; width: 100% !important; font-weight: 600 !important; font-size: 13px !important; color: #0277bd !important; padding-bottom: 6px !important; cursor: pointer !important; }',
'.nd-prog-btns-row { display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; gap: 8px !important; width: 100% !important; margin: 8px 0 !important; }',
'.nd-prog-btns-row > a, .nd-prog-btns-row > button { width: 100% !important; height: 48px !important; min-height: 48px !important; max-height: 48px !important; padding: 4px 8px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; text-align: center !important; font-size: 12px !important; line-height: 1.15 !important; }',
'main button[type="submit"], .nd-page-fullwidth-wrap button { max-height: 46px !important; }',
'main p, main span, main label, main td, main th, main li, .v-main p, .v-main span, .v-main label { line-height: 1.3 !important; }',
'main .row, main [class*="col-"], main .form-group, main .v-input { margin-top: 0 !important; margin-bottom: 6px !important; padding-top: 0 !important; padding-bottom: 0 !important; min-height: 0 !important; }',
'main .row { display: flex !important; flex-direction: column !important; width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; }',
'main [class*="col-"] { width: 100% !important; max-width: 100% !important; flex: none !important; padding-left: 0 !important; padding-right: 0 !important; }',
'main button:not(.close):not(.navbar-toggler), main .btn:not(.nd-search-btn-item), main a.btn:not(.nd-search-btn-item), main input[type="submit"], main input[type="button"] { height: auto !important; min-height: 38px !important; max-height: 46px !important; padding: 8px 14px !important; font-size: 14px !important; line-height: 1.2 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; border-radius: 8px !important; }',
'.dataTables_wrapper { width: 100% !important; max-width: 100% !important; overflow: hidden !important; }',
'.dataTables_scrollBody, .table-responsive, table.dataTable { display: block !important; width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
'table.dataTable th, table.dataTable td { white-space: normal !important; min-width: 90px !important; max-width: 220px !important; padding: 6px 8px !important; font-size: 12px !important; line-height: 1.25 !important; vertical-align: middle !important; }',
'table.dataTable th:first-child, table.dataTable td:first-child { min-width: 45px !important; max-width: 70px !important; }',
'.dataTables_paginate .pagination { display: flex !important; flex-wrap: wrap !important; justify-content: center !important; gap: 4px !important; margin: 8px 0 !important; }',
'.dataTables_paginate .paginate_button a, .dataTables_paginate .page-link { padding: 4px 8px !important; font-size: 12px !important; min-width: 28px !important; height: 28px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; }',
'.dataTables_length, .dataTables_filter { width: 100% !important; text-align: left !important; margin-bottom: 6px !important; }',
'.dataTables_filter input { width: 100% !important; height: 36px !important; margin-left: 0 !important; margin-top: 4px !important; }',
'.nd-lk-docs-box, .nd-hidden-docs { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
'main h1, main h2, main h3, main h4, .v-main h1, .v-main h2, .v-main h3 { font-size: 15px !important; line-height: 1.25 !important; margin: 4px 0 6px 0 !important; }',
'main select, main .form-control, .v-main select { height: 34px !important; min-height: 34px !important; max-height: 34px !important; padding: 2px 8px !important; margin: 0 0 3px 0 !important; font-size: 12.5px !important; }',
'.nd-filter-btns-3 { display: grid !important; grid-template-columns: 1fr 1.2fr 0.9fr !important; gap: 6px !important; width: 100% !important; margin: 6px 0 !important; }',
'.nd-filter-btns-3 > a, .nd-filter-btns-3 > button, .nd-filter-btns-3 > input { width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 38px !important; min-height: 38px !important; max-height: 38px !important; padding: 0 4px !important; margin: 0 !important; font-size: 11px !important; line-height: 1.15 !important; white-space: normal !important; text-align: center !important; }',
'.dataTables_wrapper { width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
'.dataTables_scroll, .dataTables_scrollHead, .dataTables_scrollBody { overflow: visible !important; width: max-content !important; min-width: 100% !important; }',
'.dataTables_paginate { width: 100% !important; display: flex !important; justify-content: center !important; padding: 6px 0 !important; }',
'.dataTables_paginate .pagination { display: flex !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: center !important; gap: 3px !important; margin: 0 !important; }',
'.dataTables_paginate .paginate_button a, .dataTables_paginate .page-link { min-width: 26px !important; width: auto !important; height: 28px !important; padding: 0 7px !important; font-size: 12px !important; }',
'.nd-lk-tiles-parent { background: transparent !important; box-shadow: none !important; border: none !important; padding: 0 !important; }',
'.header__content, .banner, .main-banner { display: none !important; height: 0 !important; min-height: 0 !important; margin: 0 !important; padding: 0 !important; }',
'.header, header { height: auto !important; min-height: 44px !important; padding: 6px 10px !important; margin: 0 0 6px 0 !important; background: #ffffff !important; }',
'.dropdown-menu-account, .header__account-menu { margin-top: 10px !important; padding: 6px !important; width: 100% !important; max-width: 100% !important; box-sizing: border-box !important; }',
'.dropdown-menu-account a, .dropdown-menu-account li, .header__account-menu a { display: flex !important; align-items: center !important; justify-content: flex-start !important; gap: 10px !important; padding: 8px 10px !important; margin: 0 !important; text-align: left !important; font-size: 13px !important; line-height: 1.2 !important; white-space: normal !important; }',
'.dropdown-menu-account img, .dropdown-menu-account svg, .dropdown-menu-account i, .header__account-menu img, .header__account-menu svg { position: static !important; width: 18px !important; height: 18px !important; min-width: 18px !important; max-width: 18px !important; max-height: 18px !important; margin: 0 !important; flex-shrink: 0 !important; }',
'.nd-lk-tiles-parent { display: block !important; width: 100% !important; background: #eef3f8 !important; padding: 6px !important; border-radius: 12px !important; }',
'.account-menu, .nd-grid-3 { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 8px !important; background: #eef3f8 !important; padding: 8px !important; border-radius: 12px !important; width: 100% !important; }',
'.account-menu > a, .account-menu > div, .nd-grid-3 > * { background: #ffffff !important; border: 1px solid #dbe4ee !important; border-radius: 10px !important; padding: 12px 4px !important; margin: 0 !important; min-height: 98px !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; text-align: center !important; box-shadow: 0 1px 3px rgba(0,0,0,0.04) !important; }',
'.breadcrumb { display: flex !important; flex-wrap: wrap !important; align-items: center !important; gap: 4px !important; padding: 6px 8px !important; margin: 0 0 6px 0 !important; width: 100% !important; }',
'.breadcrumb li, .breadcrumb a, .breadcrumb span { font-size: 11px !important; line-height: 1.2 !important; white-space: normal !important; word-break: break-word !important; max-width: 100% !important; }',
'.nd-group-btns-3 { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 6px !important; width: 100% !important; margin: 8px 0 !important; }',
'.nd-group-btns-3 > a, .nd-group-btns-3 > button { width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 38px !important; min-height: 38px !important; max-height: 38px !important; padding: 0 4px !important; margin: 0 !important; font-size: 11.5px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; text-align: center !important; }',
'.nd-lk-tiles-parent, .account-menu { background: transparent !important; box-shadow: none !important; border: none !important; padding: 0 !important; }',
'.nd-lk-tiles-parent .nd-grid-3 > div, .account-menu > div { background: transparent !important; border: none !important; box-shadow: none !important; padding: 0 !important; margin: 0 !important; }',
'.nd-lk-tiles-parent .nd-grid-3 > div > a, .nd-lk-tiles-parent .nd-grid-3 > a, .account-menu > div > a, .account-menu > a { width: 100% !important; height: 100% !important; min-height: 98px !important; background: #ffffff !important; border: 1px solid #dbe4ee !important; border-radius: 10px !important; padding: 12px 4px !important; margin: 0 !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; text-align: center !important; box-shadow: 0 1px 3px rgba(0,0,0,0.04) !important; }',
'.nd-grid-3::before, .nd-grid-3::after, .nd-grid-3 *::before, .nd-grid-3 *::after, .account-menu::before, .account-menu::after, .account-menu *::before, .account-menu *::after { display: none !important; content: none !important; background: none !important; }',
'.nd-grid-3 > *, .account-menu > * { position: relative !important; overflow: hidden !important; background: #ffffff !important; border: 1px solid #dbe4ee !important; border-radius: 12px !important; box-shadow: 0 1px 3px rgba(0,0,0,0.04) !important; }',
'.nd-grid-3 > * > a, .account-menu > * > a { border: none !important; box-shadow: none !important; background: transparent !important; }',
'.nd-grid-3 > *, .account-menu > * { min-height: 78px !important; height: auto !important; padding: 10px 4px !important; justify-content: center !important; gap: 6px !important; }',
'.nd-grid-3 > * > a, .account-menu > * > a { min-height: 76px !important; height: auto !important; padding: 8px 4px !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; gap: 6px !important; }',
'.nd-grid-3 img, .nd-grid-3 svg, .account-menu img, .account-menu svg { margin: 0 0 4px 0 !important; width: 22px !important; height: 22px !important; max-width: 22px !important; max-height: 22px !important; }',
'.nd-grid-3 p, .nd-grid-3 span, .nd-grid-3 div, .account-menu p, .account-menu span, .account-menu div { margin: 0 !important; padding: 0 !important; line-height: 1.15 !important; }',
'html, body { width: 100% !important; max-width: 100% !important; overflow-x: hidden !important; position: relative !important; }',
'.nd-oo-login-card { width: 78% !important; max-width: 78% !important; padding: 14px 14px !important; margin: 12px auto !important; }',
'.nd-oo-login-card h1, .nd-oo-login-card h2, .nd-oo-login-card h3, .nd-oo-login-card h4 { font-size: 16px !important; margin-bottom: 6px !important; }',
'.nd-oo-login-card label { font-size: 12.5px !important; margin-bottom: 3px !important; }',
'.nd-oo-login-card input:not([type="submit"]):not([type="button"]) { height: 36px !important; margin-bottom: 10px !important; font-size: 14px !important; }',
'.nd-oo-login-card button, .nd-oo-login-card input[type="submit"], .nd-oo-login-card .v-btn { height: 38px !important; min-height: 38px !important; max-height: 38px !important; margin-top: 14px !important; font-size: 16px !important; }',
'.breadcrumb { margin-top: 0 !important; padding-top: 4px !important; padding-bottom: 4px !important; }',
'.nd-profile-title { font-size: 12.5px !important; line-height: 1.25 !important; font-weight: 700 !important; margin: 4px 0 8px 0 !important; }',
'.nd-profile-actions-row { display: flex !important; flex-direction: row !important; gap: 8px !important; width: 100% !important; margin: 4px 0 8px 0 !important; }',
'.nd-profile-actions-row > a, .nd-profile-actions-row > button, .nd-compact-edit-btn { flex: 1 1 0 !important; width: auto !important; height: 32px !important; min-height: 32px !important; max-height: 32px !important; padding: 0 8px !important; margin: 2px 0 !important; font-size: 12px !important; border-radius: 6px !important; }',
'.nd-kv-inline-row { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: baseline !important; justify-content: flex-start !important; gap: 6px !important; width: 100% !important; padding: 4px 0 !important; margin: 0 !important; border-bottom: 1px solid #f1f5f9 !important; }',
'.nd-kv-inline-lbl { width: auto !important; max-width: none !important; flex: 0 0 auto !important; white-space: nowrap !important; font-size: 12px !important; color: #64748b !important; margin: 0 !important; padding: 0 !important; }',
'.nd-kv-inline-val { width: auto !important; max-width: none !important; flex: 1 1 auto !important; font-size: 12.5px !important; color: #1e293b !important; margin: 0 !important; padding: 0 !important; text-align: left !important; }',
'.nd-kv-stack-row { display: flex !important; flex-direction: column !important; align-items: stretch !important; width: 100% !important; padding: 5px 0 !important; margin: 0 !important; border-bottom: 1px solid #f1f5f9 !important; }',
'.nd-kv-stack-lbl { display: block !important; width: 100% !important; max-width: 100% !important; white-space: nowrap !important; overflow: hidden !important; text-overflow: ellipsis !important; font-size: 12px !important; line-height: 1.2 !important; color: #64748b !important; margin: 0 0 3px 0 !important; padding: 0 !important; text-align: left !important; }',
'.nd-kv-stack-val, .nd-kv-stack-val * { display: block !important; width: 100% !important; max-width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; padding-left: 0 !important; padding-right: 0 !important; font-size: 12.5px !important; line-height: 1.3 !important; color: #1e293b !important; text-align: left !important; white-space: normal !important; overflow-wrap: anywhere !important; }',
'.nd-acc-card-compact { padding: 0 !important; margin: 0 0 5px 0 !important; min-height: 0 !important; height: auto !important; border-radius: 8px !important; }',
'.nd-acc-head-compact { display: flex !important; align-items: center !important; justify-content: space-between !important; min-height: 34px !important; height: 34px !important; max-height: 34px !important; padding: 0 10px !important; margin: 0 !important; }',
'.nd-acc-head-compact * { margin-top: 0 !important; margin-bottom: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; font-size: 12.5px !important; line-height: 1.2 !important; }',
'.nd-acc-head-compact button, .nd-acc-head-compact .btn, .nd-acc-head-compact i, .nd-acc-head-compact svg { width: 22px !important; height: 22px !important; min-width: 22px !important; min-height: 22px !important; max-width: 22px !important; max-height: 22px !important; padding: 0 !important; }',
'.nd-prof-page-fix, .nd-prof-page-fix * { max-width: 100% !important; box-sizing: border-box !important; }',
'.nd-prof-btn-row { display: flex !important; flex-direction: row !important; align-items: center !important; justify-content: space-between !important; gap: 8px !important; width: 100% !important; max-width: 100% !important; margin: 4px 0 8px 0 !important; padding: 0 !important; }',
'.nd-prof-btn-row > * { flex: 1 1 0 !important; width: 48% !important; max-width: 48% !important; min-width: 0 !important; height: 32px !important; min-height: 32px !important; max-height: 32px !important; margin: 0 !important; padding: 0 6px !important; font-size: 12px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; border-radius: 6px !important; }',
'header, .header, .nd-header-root { height: 48px !important; min-height: 48px !important; max-height: 48px !important; padding: 4px 10px !important; margin: 0 0 6px 0 !important; overflow: visible !important; background: #ffffff !important; }',
'#loginForm .modal-dialog, #loginForm .nd-lk-modal-card { position: relative !important; top: 0 !important; margin: 0 auto !important; transform: none !important; width: calc(100vw - 24px) !important; max-width: calc(100vw - 24px) !important; padding: 14px 16px 18px 16px !important; height: auto !important; min-height: 0 !important; }',
'#loginForm .modal-body, #loginForm .modal-footer { padding: 12px 0 0 0 !important; margin: 0 !important; display: flex !important; justify-content: center !important; align-items: center !important; }',
'#loginForm .modal-body > *, #loginForm .modal-footer > * { display: flex !important; justify-content: center !important; width: 100% !important; margin: 0 auto !important; }',
'#loginForm a, #loginForm .btn, #loginForm button:not(.close) { margin: 0 auto !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; height: 40px !important; padding: 0 22px !important; }',
'.nd-prof-tbl-block, .nd-prof-tbl-block tbody { display: block !important; width: 100% !important; max-width: 100% !important; }',
'.nd-prof-tr-inline { display: flex !important; flex-direction: row !important; align-items: baseline !important; gap: 6px !important; width: 100% !important; padding: 4px 0 !important; border-bottom: 1px solid #f1f5f9 !important; }',
'.nd-prof-tr-inline > * { display: inline-block !important; width: auto !important; max-width: none !important; margin: 0 !important; padding: 0 !important; font-size: 12.5px !important; white-space: nowrap !important; }',
'.nd-prof-tr-stack { display: block !important; width: 100% !important; max-width: 100% !important; padding: 5px 0 !important; border-bottom: 1px solid #f1f5f9 !important; }',
'.nd-prof-tr-stack > *:first-child { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 0 3px 0 !important; padding: 0 !important; font-size: 12px !important; color: #64748b !important; white-space: nowrap !important; text-align: left !important; }',
'.nd-prof-tr-stack > *:last-child, .nd-prof-tr-stack > *:last-child * { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; font-size: 12.5px !important; line-height: 1.3 !important; color: #1e293b !important; text-align: left !important; white-space: normal !important; overflow-wrap: anywhere !important; }',
'header, .header, .nd-header-root { display: flex !important; flex-direction: column !important; align-items: stretch !important; justify-content: flex-start !important; height: auto !important; min-height: 44px !important; max-height: none !important; padding: 4px 10px !important; margin: 0 0 6px 0 !important; overflow: visible !important; background: #ffffff !important; }',
'header > *:not(.nd-header-fixed), .header > *:not(.nd-header-fixed), .nd-header-root > *:not(.nd-header-fixed) { position: static !important; width: 100% !important; max-width: 100% !important; float: none !important; margin-left: 0 !important; margin-right: 0 !important; }'
    ].join('\n');
document.head.appendChild(style);
}
function isRootOrUnsafe(el) {
if (!el) return true;
var tag = el.tagName;
if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN' || tag === 'HEADER' || tag === 'NAV' || tag === 'FOOTER') return true;
if (el.id === 'app' || el.id === 'root' || el.id === '__nuxt' || el.id === '__next') return true;
return false;
}
function findCommonAncestor(el1, el2) {
if (!el1 || !el2) return null;
var ancestors = [];
var cur = el1.parentElement;
while (cur && !isRootOrUnsafe(cur)) {
ancestors.push(cur);
cur = cur.parentElement;
}
cur = el2.parentElement;
while (cur && !isRootOrUnsafe(cur)) {
if (ancestors.indexOf(cur) !== -1) {
return cur;
}
cur = cur.parentElement;
}
return null;
}
function compactAncestors(el, levels) {
var cur = el ? el.parentElement : null;
for (var i = 0; i < levels && cur && !isRootOrUnsafe(cur); i++) {
cur.classList.add('nd-compact-section');
cur = cur.parentElement;
}
}
function findGridContainer(el, minChildren, maxChildren) {
var cur = el.closest('a') || el.parentElement;
for (var i = 0; i < 5 && cur; i++) {
var parent = cur.parentElement;
if (parent && !isRootOrUnsafe(parent)) {
var count = parent.children.length;
if (count >= minChildren && count <= maxChildren) {
return parent;
}
}
cur = parent;
}
return null;
}
function fixCertCardInternalLayout(card) {
if (!card || card.dataset.ndCertFixed === '1') return;
card.dataset.ndCertFixed = '1';
var textNodes = [];
card.querySelectorAll('p, span, h1, h2, h3, h4, div').forEach(function(el) {
if (el.children.length === 0 && (el.textContent || '').trim().length > 0) {
el.classList.add('nd-cert-text');
textNodes.push(el);
}
});
var mediaNodes = Array.prototype.slice.call(card.querySelectorAll('img, svg'));
if (mediaNodes.length > 0) {
var container = (textNodes[0] && textNodes[0].parentElement) ? textNodes[0].parentElement : card;
var iconsRow = document.createElement('div');
iconsRow.className = 'nd-cert-icons-row';
mediaNodes.forEach(function(media) {
iconsRow.appendChild(media);
});
container.appendChild(iconsRow);
}
}
function adaptNavigatorLayout() {
// 1. Шапка
document.querySelectorAll('header, nav, div').forEach(function(el) {
var txt = (el.textContent || '').toUpperCase();
if (txt.indexOf('ОРЕНБУРГСКАЯ ОБЛАСТЬ') !== -1 && txt.indexOf('НАВИГАТОР ДОПОЛНИТЕЛЬНОГО') !== -1 && txt.length < 180) {
var block = el;
while (block.parentElement && !isRootOrUnsafe(block.parentElement) && block.parentElement.offsetHeight < 180) {
block = block.parentElement;
}
el.classList.add('nd-header-title-wrap');
if (el.parentElement) {
el.parentElement.classList.add('nd-header-fixed');
}
if (block) {
block.classList.add('nd-header-root');
}
}
});
// 2. Направления деятельности
var elArt = null;
var elSport = null;
document.querySelectorAll('a, div, span, p, h2, h3, h4').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t === 'Художественная') elArt = el;
if (t === 'Физкультурно-спортивная' || t === 'Физкультурно-спортивное') elSport = el;
});
if (elArt && elSport) {
var dirsGrid = findCommonAncestor(elArt, elSport);
if (dirsGrid && dirsGrid.children.length >= 2) {
var outer = dirsGrid;
while (outer.parentElement && !isRootOrUnsafe(outer.parentElement) && outer.parentElement.children.length === 1) {
outer = outer.parentElement;
}
outer.classList.add('nd-hidden-dirs');
dirsGrid.classList.add('nd-hidden-dirs');
compactAncestors(outer, 5);
}
}
// 3. Синий баннер "Записаться..."
document.querySelectorAll('div, section, a').forEach(function(el) {
var txt = (el.textContent || '').trim();
if (txt.indexOf('Записаться на программу дополнительного образования') !== -1 && txt.length < 120) {
var box = el;
for (var i = 0; i < 4 && box; i++) {
if (!isRootOrUnsafe(box) && box.offsetHeight >= 50 && box.offsetHeight <= 480 && box.querySelector('a, button')) {
while (box.parentElement && !isRootOrUnsafe(box.parentElement) && box.parentElement.children.length === 1) {
box = box.parentElement;
}
if (!box.querySelector('input') && box.textContent.indexOf('Наши контакты') === -1 && box.textContent.indexOf('Что такое сертификат') === -1) {
box.classList.add('nd-hidden-block');
compactAncestors(box, 5);
}
break;
}
box = box.parentElement;
}
}
});
// 4. Карточки сертификатов
var certsGrid = null;
var elCert1 = null;
var elCert2 = null;
document.querySelectorAll('a, div, h2, h3, p, span').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t.indexOf('Что такое сертификат') !== -1 && t.length < 60) {
if (!elCert1 || el.textContent.length < elCert1.textContent.length) elCert1 = el;
}
if (t.indexOf('Как получить сертификат') !== -1 && t.length < 60) {
if (!elCert2 || el.textContent.length < elCert2.textContent.length) elCert2 = el;
}
});
if (elCert1 && elCert2) {
certsGrid = findCommonAncestor(elCert1, elCert2);
if (certsGrid && certsGrid.children.length >= 3) {
certsGrid.classList.add('nd-grid-3-certs');
certsGrid.classList.remove('nd-hidden-block');
compactAncestors(certsGrid, 5);
Array.prototype.forEach.call(certsGrid.children, function(card) {
fixCertCardInternalLayout(card);
});
}
}
// 5. Блоки "Наши контакты", "Часто задаваемые вопросы", "Информация о работе навигатора"
var infoGrid = null;
var infoTitles = ['Наши контакты', 'Часто задаваемые вопросы', 'Информация о работе навигатора'];
infoTitles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 100) {
var grid = findGridContainer(el, 3, 3);
if (grid) {
grid.classList.add('nd-grid-3');
grid.classList.remove('nd-hidden-block');
if (!infoGrid) infoGrid = grid;
compactAncestors(grid, 5);
}
}
});
});
document.querySelectorAll('.nd-grid-3 *').forEach(function(el) {
var norm = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (el.children.length === 0 && norm.indexOf('Информация о работе навигатора') !== -1 && norm.indexOf('дополнительного') !== -1) {
el.textContent = 'Информация о работе навигатора';
}
});
// 6. Блок поиска
var btnKarto = null;
var btnMap = null;
document.querySelectorAll('a, button').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').toLowerCase().trim();
if (t.indexOf('в картотеке') !== -1 && t.length < 30) btnKarto = el;
if (t.indexOf('на карте') !== -1 && t.length < 25) btnMap = el;
});
if (!btnKarto || !btnMap) {
document.querySelectorAll('div, span').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').toLowerCase().trim();
if (!btnKarto && t === 'в картотеке') btnKarto = el.closest('a, button') || el;
if (!btnMap && t === 'на карте') btnMap = el.closest('a, button') || el;
});
}
var searchInput = null;
document.querySelectorAll('input').forEach(function(inp) {
var ph = (inp.getAttribute('placeholder') || '').toLowerCase();
if (ph.indexOf('начните вводить') !== -1 || ph.indexOf('программ') !== -1) {
searchInput = inp;
}
});
if (!searchInput && btnKarto) {
var probe = btnKarto.parentElement;
for (var k = 0; k < 6 && probe && !isRootOrUnsafe(probe); k++) {
var foundInp = probe.querySelector('input[type="text"], input[type="search"], input:not([type="hidden"])');
if (foundInp) {
searchInput = foundInp;
break;
}
probe = probe.parentElement;
}
}
if (searchInput) {
searchInput.classList.add('nd-search-input-field');
}
if (btnKarto) btnKarto.classList.add('nd-search-btn-item');
if (btnMap) btnMap.classList.add('nd-search-btn-item');
if (btnKarto && btnMap) {
var btnsRow = findCommonAncestor(btnKarto, btnMap);
if (btnsRow && btnsRow.children.length >= 2) {
if (searchInput && btnsRow.contains(searchInput)) {
btnsRow.classList.add('nd-search-inner-grid');
var inputCell = searchInput;
while (inputCell.parentElement && inputCell.parentElement !== btnsRow) {
inputCell = inputCell.parentElement;
}
if (inputCell && inputCell.parentElement === btnsRow) {
inputCell.classList.add('nd-search-input-cell');
}
} else {
btnsRow.classList.add('nd-search-btns-row');
}
}
}
var searchBox = null;
if (searchInput && btnKarto) {
searchBox = findCommonAncestor(searchInput, btnKarto);
} else if (searchInput) {
searchBox = searchInput.parentElement;
while (searchBox && !isRootOrUnsafe(searchBox) && searchBox.offsetHeight < 90) {
searchBox = searchBox.parentElement;
}
}
if (searchBox && !isRootOrUnsafe(searchBox)) {
while (searchBox.parentElement && !isRootOrUnsafe(searchBox.parentElement) && searchBox.parentElement.children.length === 1) {
searchBox = searchBox.parentElement;
}
searchBox.classList.add('nd-search-hero-box');
compactAncestors(searchBox, 6);
if (infoGrid) {
var homeContainer = findCommonAncestor(searchBox, infoGrid);
if (homeContainer && !isRootOrUnsafe(homeContainer) && !homeContainer.querySelector('header, nav, footer, .nd-footer-root')) {
homeContainer.classList.add('nd-home-flex-col');
var cur = searchBox;
while (cur && cur !== homeContainer && !isRootOrUnsafe(cur)) {
if (cur.parentElement) {
cur.parentElement.classList.add('nd-home-flex-col');
}
cur.classList.add('nd-search-top-order');
cur = cur.parentElement;
}
}
}
var walk = searchBox.parentElement;
while (walk && walk.tagName !== 'BODY' && walk.tagName !== 'HTML') {
walk.style.setProperty('padding-top', '0px', 'important');
walk.style.setProperty('margin-top', '0px', 'important');
walk.style.setProperty('padding-bottom', '0px', 'important');
walk.style.setProperty('margin-bottom', '0px', 'important');
walk.style.setProperty('min-height', '0px', 'important');
var prev = walk.previousElementSibling;
while (prev) {
if (
prev.tagName !== 'HEADER' &&
prev.tagName !== 'NAV' &&
!prev.classList.contains('nd-header-root') &&
!prev.querySelector('header, nav, .nd-header-root, input, a, button') &&
(prev.innerText || '').trim() === ''
) {
prev.classList.add('nd-hidden-block');
}
prev = prev.previousElementSibling;
}
var next = walk.nextElementSibling;
while (next) {
if (
next.tagName !== 'FOOTER' &&
!next.classList.contains('nd-footer-root') &&
!next.querySelector('footer, .nd-footer-root, input, a, button') &&
(next.innerText || '').trim() === ''
) {
next.classList.add('nd-hidden-block');
}
next = next.nextElementSibling;
}
walk = walk.parentElement;
}
var headerEl = document.querySelector('.nd-header-root') || document.querySelector('header') || document.querySelector('nav');
if (headerEl) {
var hRect = headerEl.getBoundingClientRect();
var sRect = searchBox.getBoundingClientRect();
if (sRect.top - hRect.bottom > 22) {
document.querySelectorAll('div, section, main').forEach(function(el) {
if (el === headerEl || headerEl.contains(el) || el.contains(headerEl)) return;
if (el === searchBox || searchBox.contains(el)) return;
var r = el.getBoundingClientRect();
if (r.top >= hRect.bottom - 5 && r.bottom <= sRect.top + 5 && r.height > 20 && (el.innerText || '').trim() === '' && !el.querySelector('input, a, button')) {
el.classList.add('nd-hidden-block');
}
if (el.contains(searchBox)) {
el.style.setProperty('padding-top', '0px', 'important');
el.style.setProperty('margin-top', '0px', 'important');
el.style.setProperty('min-height', '0px', 'important');
if (r.height > sRect.height + 24) {
el.style.setProperty('height', 'auto', 'important');
}
}
});
}
}
}
// 7. Внутренние страницы (/blog/item/... и /doc/certificate)
var elNews1 = null;
var elNews2 = null;
document.querySelectorAll('a, div, span, li, p').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t === 'Актуальные новости') {
if (!elNews1 || el.innerHTML.length < elNews1.innerHTML.length) elNews1 = el;
}
if (t === 'Архив новостей') {
if (!elNews2 || el.innerHTML.length < elNews2.innerHTML.length) elNews2 = el;
}
});
if (elNews1 && elNews2) {
var newsSidebar = findCommonAncestor(elNews1, elNews2);
if (newsSidebar && !isRootOrUnsafe(newsSidebar) && newsSidebar.textContent.indexOf('Дата создания:') === -1) {
while (newsSidebar.parentElement && !isRootOrUnsafe(newsSidebar.parentElement) && newsSidebar.parentElement.children.length === 1) {
newsSidebar = newsSidebar.parentElement;
}
newsSidebar.classList.add('nd-hidden-block');
compactAncestors(newsSidebar, 5);
}
}
var elHome = null;
var elSecondCrumb = null;
document.querySelectorAll('a, span, li, div').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t === 'Главная' && !el.closest('header') && !el.closest('nav')) {
if (!elHome || el.innerHTML.length < elHome.innerHTML.length) elHome = el;
}
if ((t === 'Родителям' || t === 'О сертификате') && !el.closest('header') && !el.closest('nav')) {
if (!elSecondCrumb || el.innerHTML.length < elSecondCrumb.innerHTML.length) elSecondCrumb = el;
}
});
if (elHome && elSecondCrumb) {
var crumbs = findCommonAncestor(elHome, elSecondCrumb);
if (crumbs && !isRootOrUnsafe(crumbs)) {
crumbs.classList.add('nd-breadcrumb-row');
compactAncestors(crumbs, 5);
}
}
document.querySelectorAll('h1, h2').forEach(function(h) {
if (h.closest('header') || h.closest('nav') || h.closest('footer')) return;
var txt = (h.textContent || '').trim();
if (txt.length > 3 && txt.length < 180) {
h.classList.add('nd-page-title-fit');
var p = h.parentElement;
for (var i = 0; i < 4 && p && !isRootOrUnsafe(p); i++) {
if (!p.querySelector('header, nav, footer, .nd-footer-root')) {
p.classList.add('nd-page-fullwidth-wrap');
}
p = p.parentElement;
}
}
});
document.querySelectorAll('div, span, p').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t.indexOf('Дата создания:') !== -1 && t.length < 70) {
if (el.parentElement && !isRootOrUnsafe(el.parentElement)) {
el.parentElement.classList.add('nd-article-meta-row');
}
var card = el.parentElement;
while (card && !isRootOrUnsafe(card) && card.offsetHeight < 220) {
card = card.parentElement;
}
if (card && !isRootOrUnsafe(card)) {
card.classList.add('nd-article-card');
var wrap = card.parentElement;
for (var j = 0; j < 4 && wrap && !isRootOrUnsafe(wrap); j++) {
if (!wrap.querySelector('header, nav, footer, .nd-footer-root')) {
wrap.classList.add('nd-page-fullwidth-wrap');
}
wrap = wrap.parentElement;
}
compactAncestors(card, 4);
}
}
});
var certPhrases = [
'Что такое сертификат?',
'Как получить сертификат?',
'На что использовать сертификат?',
'Сертификат — это Ваша возможность'
];
certPhrases.forEach(function(phrase) {
document.querySelectorAll('h1, h2, h3, p, div').forEach(function(el) {
if (el.closest('header') || el.closest('nav') || el.closest('.nd-grid-3-certs')) return;
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t.indexOf(phrase) !== -1 && t.length < 350) {
var card = el.parentElement;
while (
card &&
card.parentElement &&
!isRootOrUnsafe(card.parentElement) &&
card.parentElement.textContent.indexOf('Главная') === -1 &&
card.parentElement.textContent.indexOf('Навигатор дополнительного образования') === -1 &&
!card.parentElement.querySelector('header, nav, footer, .nd-footer-root')
) {
card = card.parentElement;
}
if (card && !isRootOrUnsafe(card)) {
card.classList.add('nd-cert-doc-card');
card.querySelectorAll('img, svg, i').forEach(function(media) {
media.style.setProperty('display', 'none', 'important');
});
card.querySelectorAll('*').forEach(function(child) {
child.style.setProperty('background-image', 'none', 'important');
});
card.style.setProperty('background-image', 'none', 'important');
}
}
});
});
// 8. Модальное окно "Личный кабинет / Вход через ГИС ЕЛК"
document.querySelectorAll('a, button, div, span').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t === 'Вход через ГИС ЕЛК') {
var btnEl = el.closest('a, button, [role="button"]') || el;
btnEl.classList.add('nd-lk-modal-btn-center');
btnEl.style.setProperty('position', 'static', 'important');
btnEl.style.setProperty('top', 'auto', 'important');
btnEl.style.setProperty('bottom', 'auto', 'important');
btnEl.style.setProperty('left', 'auto', 'important');
btnEl.style.setProperty('right', 'auto', 'important');
btnEl.style.setProperty('transform', 'none', 'important');
btnEl.style.setProperty('display', 'inline-flex', 'important');
btnEl.style.setProperty('align-items', 'center', 'important');
btnEl.style.setProperty('justify-content', 'center', 'important');
btnEl.style.setProperty('white-space', 'nowrap', 'important');
btnEl.style.setProperty('width', 'auto', 'important');
btnEl.style.setProperty('min-width', '210px', 'important');
btnEl.style.setProperty('height', '42px', 'important');
btnEl.style.setProperty('min-height', '42px', 'important');
btnEl.style.setProperty('max-height', '42px', 'important');
btnEl.style.setProperty('padding', '0 24px', 'important');
btnEl.style.setProperty('margin', '16px auto 4px auto', 'important');
var card = btnEl.parentElement;
while (
card &&
card.parentElement &&
!isRootOrUnsafe(card.parentElement) &&
!card.parentElement.querySelector('header, nav, footer, .nd-footer-root') &&
card.parentElement.offsetWidth > 0 &&
card.parentElement.offsetWidth < window.innerWidth
) {
card = card.parentElement;
}
if (card && !isRootOrUnsafe(card)) {
card.classList.add('nd-lk-modal-card');
card.style.setProperty('transform', 'translateY(48px)', 'important');
card.style.setProperty('margin-top', '48px', 'important');
card.style.setProperty('height', 'auto', 'important');
card.style.setProperty('min-height', '0px', 'important');
card.style.setProperty('z-index', '1005', 'important');
card.querySelectorAll('*').forEach(function(inner) {
if (inner === btnEl || btnEl.contains(inner)) return;
inner.style.setProperty('position', 'static', 'important');
inner.style.setProperty('top', 'auto', 'important');
inner.style.setProperty('bottom', 'auto', 'important');
inner.style.setProperty('left', 'auto', 'important');
inner.style.setProperty('right', 'auto', 'important');
inner.style.setProperty('transform', 'none', 'important');
inner.style.setProperty('height', 'auto', 'important');
inner.style.setProperty('min-height', '0px', 'important');
inner.style.setProperty('max-height', 'none', 'important');
inner.style.setProperty('margin-top', '0px', 'important');
inner.style.setProperty('margin-bottom', '0px', 'important');
if (inner.tagName !== 'HR') {
inner.style.setProperty('padding-top', '2px', 'important');
inner.style.setProperty('padding-bottom', '2px', 'important');
}
});
}
}
});
// 9. Страница "Вход в систему" (Логин / Пароль)
document.querySelectorAll('h1, h2, h3, h4, div, p, span').forEach(function(el) {
if (el.closest('header') || el.closest('nav') || el.closest('footer')) return;
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t === 'Вход в систему') {
var box = el.parentElement;
while (box && !isRootOrUnsafe(box) && box.querySelectorAll('input').length < 2) {
box = box.parentElement;
}
if (box && !isRootOrUnsafe(box) && !box.querySelector('header, nav, footer, .nd-footer-root')) {
while (
box.parentElement &&
!isRootOrUnsafe(box.parentElement) &&
!box.parentElement.querySelector('header, nav, footer, .nd-footer-root') &&
box.parentElement.querySelectorAll('input').length === 2 &&
box.parentElement.offsetHeight < 520
) {
box = box.parentElement;
}
box.classList.add('nd-oo-login-card');
box.style.setProperty('display', 'block', 'important');
box.style.setProperty('width', '86%', 'important');
box.style.setProperty('max-width', '86%', 'important');
box.style.setProperty('margin', '6px auto 10px auto', 'important');
box.querySelectorAll('*').forEach(function(child) {
if (child.tagName === 'INPUT') return;
var bt = (child.value || child.textContent || '').replace(/\s+/g, ' ').trim();
if (bt === 'Войти') return;
child.style.setProperty('display', 'block', 'important');
child.style.setProperty('padding-left', '0px', 'important');
child.style.setProperty('padding-right', '0px', 'important');
child.style.setProperty('margin-left', '0px', 'important');
child.style.setProperty('margin-right', '0px', 'important');
child.style.setProperty('width', '100%', 'important');
child.style.setProperty('max-width', '100%', 'important');
child.style.setProperty('flex', 'none', 'important');
child.style.setProperty('text-align', 'left', 'important');
});
box.querySelectorAll('input').forEach(function(inp) {
if (inp.type === 'submit' || inp.type === 'button') return;
inp.style.setProperty('display', 'block', 'important');
inp.style.setProperty('width', '100%', 'important');
inp.style.setProperty('min-width', '100%', 'important');
inp.style.setProperty('max-width', '100%', 'important');
});
box.querySelectorAll('button, [type="submit"], [type="button"], .v-btn, .btn, a, [role="button"]').forEach(function(btn) {
var bt = (btn.value || btn.textContent || '').replace(/\s+/g, ' ').trim();
if (bt === 'Войти') {
btn.classList.add('nd-oo-login-submit-btn');
btn.style.setProperty('display', 'flex', 'important');
btn.style.setProperty('align-items', 'center', 'important');
btn.style.setProperty('justify-content', 'center', 'important');
btn.style.setProperty('width', '78%', 'important');
btn.style.setProperty('max-width', '78%', 'important');
btn.style.setProperty('min-width', '78%', 'important');
btn.style.setProperty('height', '42px', 'important');
btn.style.setProperty('min-height', '42px', 'important');
btn.style.setProperty('max-height', '42px', 'important');
btn.style.setProperty('padding', '0 20px', 'important');
btn.style.setProperty('margin', '22px auto 0 auto', 'important');
btn.style.setProperty('font-size', '18px', 'important');
btn.style.setProperty('font-weight', '600', 'important');
btn.style.setProperty('text-align', 'center', 'important');
btn.querySelectorAll('*').forEach(function(innerBtnSpan) {
innerBtnSpan.style.setProperty('display', 'inline', 'important');
innerBtnSpan.style.setProperty('width', 'auto', 'important');
innerBtnSpan.style.setProperty('text-align', 'center', 'important');
innerBtnSpan.style.setProperty('font-size', '18px', 'important');
innerBtnSpan.style.setProperty('font-weight', '600', 'important');
});
}
});
var p = box;
for (var m = 0; m < 6 && p && !isRootOrUnsafe(p); m++) {
if (!p.querySelector('header, nav, footer, .nd-footer-root')) {
p.classList.add('nd-oo-login-parent-reset');
p.style.setProperty('padding-top', '0px', 'important');
p.style.setProperty('padding-bottom', '0px', 'important');
p.style.setProperty('margin-top', '0px', 'important');
p.style.setProperty('margin-bottom', '0px', 'important');
p.style.setProperty('min-height', '0px', 'important');
var prevSib = p.previousElementSibling;
while (prevSib) {
if (!prevSib.querySelector('input, header, nav, footer') && (prevSib.innerText || '').trim() === '') {
prevSib.classList.add('nd-hidden-block');
}
prevSib = prevSib.previousElementSibling;
}
var nextSib = p.nextElementSibling;
while (nextSib) {
if (!nextSib.querySelector('input, header, nav, footer, .nd-footer-root') && (nextSib.innerText || '').trim() === '') {
nextSib.classList.add('nd-hidden-block');
}
nextSib = nextSib.nextElementSibling;
}
}
p = p.parentElement;
}
}
}
});
    // v43: Фикс окна "Личный кабинет" (заголовок в 1 строку, крестик в угол, кнопка ГИС ЕЛК внутри карточки)
    document.querySelectorAll('a, button, div, span').forEach(function(el) {
      var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === 'Вход через ГИС ЕЛК') {
        var btnEl = el.closest('a, button, [role="button"]') || el;
        var dlgCard = btnEl.closest('.v-card, .v-dialog, [role="dialog"]') || btnEl.parentElement.parentElement;
        if (dlgCard && !isRootOrUnsafe(dlgCard)) {
          dlgCard.classList.add('nd-lk-modal-card');
          dlgCard.style.setProperty('position', 'relative', 'important');
          dlgCard.style.setProperty('height', 'auto', 'important');
          dlgCard.style.setProperty('min-height', '0px', 'important');
          dlgCard.style.setProperty('padding', '14px 16px 20px 16px', 'important');
          if (btnEl.parentElement && btnEl.parentElement !== dlgCard) {
            btnEl.parentElement.classList.add('nd-lk-modal-btn-wrap');
            btnEl.parentElement.style.setProperty('position', 'static', 'important');
            btnEl.parentElement.style.setProperty('bottom', 'auto', 'important');
            btnEl.parentElement.style.setProperty('transform', 'none', 'important');
            btnEl.parentElement.style.setProperty('margin', '14px 0 0 0', 'important');
          }
          dlgCard.querySelectorAll('h1, h2, h3, h4, div, span, p').forEach(function(h) {
            if ((h.textContent || '').replace(/\s+/g, ' ').trim() === 'Личный кабинет' && h.children.length === 0) {
              h.style.setProperty('white-space', 'nowrap', 'important');
              h.style.setProperty('font-size', '20px', 'important');
              if (h.parentElement && h.parentElement !== dlgCard) h.parentElement.classList.add('nd-lk-modal-title-row');
            }
          });
          dlgCard.querySelectorAll('button, a, span, i, div').forEach(function(x) {
            var xt = (x.textContent || '').trim();
            if ((xt === '×' || xt === '✕' || xt === 'x' || xt === 'X' || (x.className && String(x.className).indexOf('close') !== -1)) && x !== dlgCard && !x.contains(btnEl) && x.offsetWidth <= 50) {
              x.classList.add('nd-lk-modal-close-btn');
              x.style.setProperty('position', 'absolute', 'important');
              x.style.setProperty('top', '8px', 'important');
              x.style.setProperty('right', '10px', 'important');
              x.style.setProperty('width', '34px', 'important');
              x.style.setProperty('height', '34px', 'important');
              x.style.setProperty('font-size', '26px', 'important');
              x.style.setProperty('display', 'flex', 'important');
              x.style.setProperty('align-items', 'center', 'important');
              x.style.setProperty('justify-content', 'center', 'important');
            }
          });
        }
      }
    });

    // v43: Фикс карточки "Вход в систему" (убираем левый отступ формы и сжимаем высоту кнопки Войти)
    document.querySelectorAll('.nd-oo-login-card').forEach(function(card) {
      card.style.setProperty('padding', '18px 16px', 'important');
      card.style.setProperty('margin', '18px auto 14px auto', 'important');
      card.querySelectorAll('div, form, section, [class*="col-"], .row').forEach(function(w) {
        w.style.setProperty('padding-left', '0px', 'important');
        w.style.setProperty('padding-right', '0px', 'important');
        w.style.setProperty('margin-left', '0px', 'important');
        w.style.setProperty('margin-right', '0px', 'important');
      });
      card.querySelectorAll('button, input[type="submit"], input[type="button"], .v-btn, [role="button"]').forEach(function(b) {
        var bt = (b.value || b.textContent || '').replace(/\s+/g, ' ').trim();
        if (bt === 'Войти') {
          b.classList.add('nd-oo-login-submit-btn');
          b.style.setProperty('display', 'flex', 'important');
          b.style.setProperty('align-items', 'center', 'important');
          b.style.setProperty('justify-content', 'center', 'important');
          b.style.setProperty('width', '78%', 'important');
          b.style.setProperty('min-width', '78%', 'important');
          b.style.setProperty('max-width', '78%', 'important');
          b.style.setProperty('height', '44px', 'important');
          b.style.setProperty('min-height', '44px', 'important');
          b.style.setProperty('max-height', '44px', 'important');
          b.style.setProperty('margin', '22px auto 4px auto', 'important');
          b.style.setProperty('font-size', '19px', 'important');
          b.style.setProperty('font-weight', '600', 'important');
          b.style.setProperty('text-align', 'center', 'important');
        }
      });
    });

        // v44: Фикс шапки (высота 44px), центрирование кнопки ГИС ЕЛК и кнопки Войти
    
    document.querySelectorAll('.nd-lk-modal-card').forEach(function(dlgCard) {
      var btnEl = dlgCard.querySelector('.nd-lk-modal-btn-center');
      if (btnEl) {
        btnEl.style.setProperty('margin', '16px auto 0 auto', 'important');
        btnEl.style.setProperty('float', 'none', 'important');
      }
      var closeX = dlgCard.parentElement ? dlgCard.parentElement.querySelector('.nd-lk-modal-close-btn') : null;
      if (closeX && closeX.parentElement !== dlgCard) {
        dlgCard.appendChild(closeX);
      }
    });
    document.querySelectorAll('.nd-oo-login-card button, .nd-oo-login-card input[type="submit"], .nd-oo-login-card .v-btn').forEach(function(b) {
      b.style.setProperty('display', 'flex', 'important');
      b.style.setProperty('align-items', 'center', 'important');
      b.style.setProperty('justify-content', 'center', 'important');
      b.style.setProperty('width', '78%', 'important');
      b.style.setProperty('min-width', '78%', 'important');
      b.style.setProperty('max-width', '78%', 'important');
      b.style.setProperty('height', '44px', 'important');
      b.style.setProperty('min-height', '44px', 'important');
      b.style.setProperty('max-height', '44px', 'important');
      b.style.setProperty('margin', '20px auto 0 auto', 'important');
      b.style.setProperty('font-size', '19px', 'important');
      b.style.setProperty('text-align', 'center', 'important');
      b.querySelectorAll('*').forEach(function(sp) {
        sp.style.setProperty('display', 'inline-block', 'important');
        sp.style.setProperty('width', 'auto', 'important');
        sp.style.setProperty('text-align', 'center', 'important');
        sp.style.setProperty('margin', '0 auto', 'important');
      });
    });

        // v46: Убираем лишнюю высоту шапки и выравниваем открытое бургер-меню
    var hdrFixed = document.querySelector('.nd-header-fixed');
    if (hdrFixed) {
      var curH = hdrFixed;
      while (curH && curH.tagName !== 'BODY' && curH.tagName !== 'HTML') {
        if (!curH.querySelector('input') && curH.textContent.indexOf('Наши контакты') === -1) {
          curH.style.setProperty('height', 'auto', 'important');
          curH.style.setProperty('min-height', '0px', 'important');
          curH.style.setProperty('max-height', 'none', 'important');
          if (curH !== hdrFixed) {
            curH.style.setProperty('padding-top', '2px', 'important');
            curH.style.setProperty('padding-bottom', '2px', 'important');
          }
        }
        curH = curH.parentElement;
      }
    }
    var navMain = null, navCert = null;
    document.querySelectorAll('a, div, span, li').forEach(function(el) {
      var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === 'Главная' && !el.closest('.nd-breadcrumb-row') && (!navMain || el.innerHTML.length < navMain.innerHTML.length)) navMain = el;
      if (t === 'Обратная связь' && (!navCert || el.innerHTML.length < navCert.innerHTML.length)) navCert = el;
    });
    if (navMain && navCert) {
      var menuBox = findCommonAncestor(navMain, navCert);
      if (menuBox && !isRootOrUnsafe(menuBox) && menuBox.textContent.indexOf('Наши контакты') === -1) {
        menuBox.classList.add('nd-mobile-nav-list');
      }
    }
    document.querySelectorAll('a, button, div').forEach(function(el) {
      var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === 'Вход для ОО' && el.parentElement && !isRootOrUnsafe(el.parentElement)) {
        el.parentElement.classList.add('nd-mobile-login-menu');
      }
    });

        // v50: Скрытие поиска и пустого отступа на странице /Account/Login
    if (document.querySelector('.nd-oo-login-card') || window.location.href.toLowerCase().indexOf('login') !== -1) {
      document.querySelectorAll('.nd-search-hero-box').forEach(function(sb) {
        sb.style.setProperty('display', 'none', 'important');
      });
      var hdr50 = document.querySelector('.nd-header-root') || document.querySelector('header');
      var card50 = document.querySelector('.nd-oo-login-card');
      if (hdr50 && card50) {
        var hb50 = hdr50.getBoundingClientRect().bottom;
        var ct50 = card50.getBoundingClientRect().top;
        document.querySelectorAll('div, section').forEach(function(el) {
          if (el === hdr50 || hdr50.contains(el) || el.contains(hdr50)) return;
          if (el === card50 || card50.contains(el) || el.contains(card50)) return;
          var r = el.getBoundingClientRect();
          if (r.height > 15 && r.top >= hb50 - 5 && r.bottom <= ct50 + 5 && (el.innerText || '').trim() === '') {
            el.style.setProperty('display', 'none', 'important');
          }
        });
      }
    }

        // v54: Фикс шапки на всех страницах, скрытие поиска в ЛК, оформление блоков .docx и скрытие закрытых модалок
    var hdr54 = document.querySelector('.nd-header-root') || document.querySelector('header');
    if (hdr54) {
      var p54 = hdr54.parentElement;
      while (p54 && p54.tagName !== 'BODY' && p54.tagName !== 'HTML') {
        p54.style.setProperty('height', 'auto', 'important');
        p54.style.setProperty('min-height', '0px', 'important');
        p54.style.setProperty('max-height', 'none', 'important');
        p54 = p54.parentElement;
      }
      var fixed54 = hdr54.querySelector('.nd-header-fixed');
      if (fixed54) {
        hdr54.querySelectorAll('div, ul').forEach(function(d) {
          if (false) {
            d.style.setProperty('display', 'none', 'important');
          }
        });
      }
    }

    document.querySelectorAll('a').forEach(function(a) {
      if ((a.textContent || '').indexOf('.docx') !== -1 || (a.textContent || '').indexOf('Инструкция по') !== -1) {
        var box = a.parentElement;
        while (box && box.parentElement && !box.parentElement.querySelector('.nd-grid-3') && box.parentElement.tagName !== 'MAIN' && box.parentElement.tagName !== 'BODY' && box.parentElement.offsetHeight < 360) {
          box = box.parentElement;
        }
        if (box && !isRootOrUnsafe(box)) box.classList.add('nd-lk-docs-box');
      }
    });

    var path54 = window.location.pathname.toLowerCase();
    var isHome54 = (path54 === '/' || path54 === '/home' || path54 === '/home/index');
    if (!isHome54 && (document.querySelector('.nd-breadcrumb-row') || document.querySelector('.nd-lk-docs-box') || document.querySelector('.dataTables_wrapper') || path54.indexOf('/acc') !== -1 || path54.indexOf('/login') !== -1)) {
      document.querySelectorAll('.nd-search-hero-box').forEach(function(sb) {
        sb.style.setProperty('display', 'none', 'important');
      });
    }

        // v57: Компактный сворачиваемый блок инструкций .docx и выравнивание кнопок "Выгрузить в Excel / Добавить..."
    document.querySelectorAll('.nd-lk-docs-box').forEach(function(box) {
      if (box.dataset.ndDocsToggle === '1') return;
      box.dataset.ndDocsToggle = '1';
      if (box.offsetHeight > 110) {
        box.classList.add('nd-docs-collapsed');
        var bar = document.createElement('div');
        bar.className = 'nd-docs-toggle-bar';
        bar.innerHTML = '<span>Инструкции по работе с разделом (.docx)</span><span>▼</span>';
        bar.onclick = function() {
          var collapsed = box.classList.toggle('nd-docs-collapsed');
          bar.lastChild.textContent = collapsed ? '▼' : '▲';
        };
        box.insertBefore(bar, box.firstChild);
      }
    });
    var btnExcel = null, btnAddProg = null;
    document.querySelectorAll('a, button').forEach(function(b) {
      var t = (b.textContent || '').replace(/\s+/g, ' ').trim();
      if (t.indexOf('Выгрузить в Excel') !== -1) btnExcel = b;
      if (t.indexOf('Добавить краткосрочную программу') !== -1) btnAddProg = b;
    });
    if (btnExcel && btnAddProg) {
      var pRow = findCommonAncestor(btnExcel, btnAddProg);
      if (pRow && !isRootOrUnsafe(pRow)) pRow.classList.add('nd-prog-btns-row');
    }

        // v60: Скрытие всех блоков с инструкциями .docx, пустоты под шапкой, фикс 3 кнопок фильтра и пагинации
    document.querySelectorAll('a').forEach(function(a) {
      var t = (a.textContent || '').trim();
      if (t.indexOf('.docx') !== -1 || t.indexOf('Инструкция по') !== -1 || t.indexOf('Подача заявления на дополнительное') !== -1 || t.indexOf('Описание раздела') !== -1) {
        var box = a.parentElement;
        while (box && box.parentElement && !isRootOrUnsafe(box.parentElement) && !box.parentElement.querySelector('table, .nd-breadcrumb-row, .nd-grid-3') && box.parentElement.offsetHeight < 500) {
          box = box.parentElement;
        }
        if (box && !isRootOrUnsafe(box)) box.classList.add('nd-hidden-docs');
      }
    });
    var hdr60 = document.querySelector('.nd-header-root') || document.querySelector('header');
    var crumb60 = document.querySelector('.nd-breadcrumb-row') || document.querySelector('main h1, main h2, main h3');
    if (hdr60 && crumb60) {
      var hb60 = hdr60.getBoundingClientRect().bottom;
      var ct60 = crumb60.getBoundingClientRect().top;
      if (ct60 - hb60 > 20) {
        document.querySelectorAll('div, section').forEach(function(el) {
          if (el === hdr60 || hdr60.contains(el) || el.contains(hdr60)) return;
          if (el === crumb60 || crumb60.contains(el) || el.contains(crumb60)) return;
          var r = el.getBoundingClientRect();
          if (r.height > 15 && r.top >= hb60 - 5 && r.bottom <= ct60 + 5 && (el.innerText || '').trim() === '') {
            el.style.setProperty('display', 'none', 'important');
          }
        });
      }
    }
    var bFilt = null, bReset = null;
    document.querySelectorAll('a, button, input[type="submit"], input[type="button"]').forEach(function(b) {
      var t = (b.value || b.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === 'Фильтровать') bFilt = b;
      if (t.indexOf('Сброс') !== -1) bReset = b;
    });
    if (bFilt && bReset) {
      var fRow = findCommonAncestor(bFilt, bReset);
      if (fRow && !isRootOrUnsafe(fRow) && !fRow.closest('.filters-order') && fRow.children.length >= 2 && fRow.children.length <= 4) {
        fRow.classList.add('nd-filter-btns-3');
      }
    }
    document.querySelectorAll('.dataTables_paginate a, .dataTables_paginate button, .page-link').forEach(function(pBtn) {
      var pt = (pBtn.textContent || '').trim();
      if (pt.indexOf('Предыдущ') !== -1) pBtn.textContent = '‹';
      if (pt.indexOf('Следующ') !== -1) pBtn.textContent = '›';
    });

        // v62: Убираем белый фон у родительских обёрток плиток в Личном кабинете
    document.querySelectorAll('.nd-grid-3').forEach(function(g) {
      g.classList.add('nd-lk-tiles-parent');
      if (g.parentElement && !isRootOrUnsafe(g.parentElement)) g.parentElement.classList.add('nd-lk-tiles-parent');
    });

        // v63: Точные правила на основе исходного HTML (шапка, меню аккаунта, плитки, страница группы)
    document.querySelectorAll('.header__content').forEach(function(el) {
      el.style.setProperty('display', 'none', 'important');
    });
    var bEditG = null, bSchedG = null;
    document.querySelectorAll('a, button').forEach(function(b) {
      var t = (b.textContent || '').replace(/\s+/g, ' ').trim();
      if (t === 'Изменить') bEditG = b;
      if (t === 'Расписание') bSchedG = b;
    });
    if (bEditG && bSchedG) {
      var gRow = findCommonAncestor(bEditG, bSchedG);
      if (gRow && !isRootOrUnsafe(gRow) && gRow.children.length >= 2 && gRow.children.length <= 4) {
        gRow.classList.add('nd-group-btns-3');
      }
    }
    document.querySelectorAll('table:not(.dataTable) tr').forEach(function(tr) {
      if (tr.closest('header') || tr.closest('nav') || tr.closest('.dataTables_wrapper')) return;
      if (tr.children.length === 2) {
        var c1 = tr.children[0], c2 = tr.children[1];
        var t1 = (c1.textContent || '').trim(), t2 = (c2.textContent || '').trim();
        if (t1.length > 2 && t1.length < 120 && (t2.length > 0 || c2.querySelector('img, a'))) {
          tr.classList.add('nd-profile-field-row');
          c1.classList.add('nd-profile-field-label');
          c2.classList.add('nd-profile-field-val');
        }
      }
    });

        // v67: Удаляем пустые элементы-разделители внутри сетки плиток Личного кабинета
    document.querySelectorAll('.nd-grid-3, .account-menu').forEach(function(grid) {
      Array.prototype.slice.call(grid.children).forEach(function(ch) {
        if ((ch.textContent || '').trim() === '' && !ch.querySelector('img, svg, a')) {
          ch.style.setProperty('display', 'none', 'important');
        }
      });
    });

        // v69: Фикс отступа над хлебными крошками, полей Профиля и высоты свёрнутых аккордеонов
    var hdr69 = document.querySelector('.nd-header-root') || document.querySelector('header');
    var bc69 = document.querySelector('.breadcrumb, .nd-breadcrumb-row');
    if (hdr69 && bc69) {
      var cur69 = bc69;
      while (cur69 && cur69 !== document.body && !cur69.contains(hdr69)) {
        cur69.style.setProperty('margin-top', '0px', 'important');
        cur69.style.setProperty('padding-top', '2px', 'important');
        var prev69 = cur69.previousElementSibling;
        while (prev69 && prev69 !== hdr69 && !prev69.contains(hdr69)) {
          if ((prev69.innerText || '').trim() === '' && !prev69.querySelector('input, select, table, a, button')) {
            prev69.style.setProperty('display', 'none', 'important');
          }
          prev69 = prev69.previousElementSibling;
        }
        cur69 = cur69.parentElement;
      }
    }

    document.querySelectorAll('div, tr, dl, p').forEach(function(row) {
      if (row.closest('header') || row.closest('nav') || row.closest('.dataTables_wrapper') || row.closest('.nd-grid-3')) return;
      if (row.children.length === 2) {
        var c1 = row.children[0], c2 = row.children[1];
        var t1 = (c1.textContent || '').replace(/\s+/g, ' ').trim();
        var t2 = (c2.textContent || '').replace(/\s+/g, ' ').trim();
        if (t1.length > 2 && t1.length < 90 && t1.slice(-1) === ':' && (t2.length > 0 || c2.querySelector('img, a'))) {
          row.classList.remove('nd-profile-field-row', 'nd-kv-inline-row', 'nd-kv-stack-row');
          c1.classList.remove('nd-profile-field-label', 'nd-kv-inline-lbl', 'nd-kv-stack-lbl');
          c2.classList.remove('nd-profile-field-val', 'nd-kv-inline-val', 'nd-kv-stack-val');
          if (t2.length > 0 && t2.length <= 24 && !c2.querySelector('img')) {
            row.classList.add('nd-kv-inline-row');
            c1.classList.add('nd-kv-inline-lbl');
            c2.classList.add('nd-kv-inline-val');
          } else {
            row.classList.add('nd-kv-stack-row');
            c1.classList.add('nd-kv-stack-lbl');
            c2.classList.add('nd-kv-stack-val');
          }
        }
      }
    });

    var accTitles = []; var _skipAcc = ['Основное', 'Адреса', 'Сертификаты', 'Ответственные', 'Финансы', 'Подтверждения деятельности', 'Прочее'];
    document.querySelectorAll('div, span, h2, h3, h4, a, button').forEach(function(el) {
      if (el.closest('header') || el.closest('nav') || el.closest('.nd-grid-3') || el.closest('.account-menu')) return;
      var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
      if (accTitles.indexOf(t) !== -1 && el.children.length === 0) {
        var headRow = el.parentElement;
        while (headRow && !isRootOrUnsafe(headRow) && headRow.offsetHeight < 95 && headRow.children.length === 1) {
          headRow = headRow.parentElement;
        }
        if (headRow && !isRootOrUnsafe(headRow) && headRow.offsetHeight <= 110) {
          headRow.classList.add('nd-acc-head-compact');
          if (headRow.parentElement && !isRootOrUnsafe(headRow.parentElement)) {
            headRow.parentElement.classList.add('nd-acc-card-compact');
          }
        }
      }
    });

        // v70: Прямое переопределение инлайн-стилей страницы Профиля
    var isProf70 = window.location.href.toLowerCase().indexOf('profile') !== -1 || document.body.textContent.indexOf('Публичное наименование:') !== -1;
    if (isProf70) {
      document.querySelectorAll('h1, h2, h3, h4, div').forEach(function(el) {
        if (el.closest('header') || el.closest('nav')) return;
        var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
        if (t.indexOf('Муниципальное бюджетное') === 0 && t.length < 220 && el.children.length <= 1) {
          el.style.setProperty('font-size', '12.5px', 'important');
          el.style.setProperty('line-height', '1.25', 'important');
          el.style.setProperty('margin', '4px 0 6px 0', 'important');
          el.style.setProperty('padding', '0', 'important');
        }
      });

      var bEd = null, bSp = null;
      document.querySelectorAll('a, button').forEach(function(b) {
        var t = (b.textContent || '').replace(/\s+/g, ' ').trim();
        if (t === 'Изменить' && !bEd) bEd = b;
        if (t === 'Специалисты' && !bSp) bSp = b;
      });
      if (bEd && bSp) {
        var rBtn = findCommonAncestor(bEd, bSp);
        if (rBtn && !isRootOrUnsafe(rBtn)) {
          rBtn.classList.add('nd-prof-btn-row');
          rBtn.style.setProperty('margin-left', '0px', 'important');
          rBtn.style.setProperty('margin-right', '0px', 'important');
          rBtn.style.setProperty('padding-left', '0px', 'important');
          rBtn.style.setProperty('padding-right', '0px', 'important');
          rBtn.style.setProperty('width', '100%', 'important');
          [bEd, bSp].forEach(function(btn) {
            btn.style.setProperty('height', '32px', 'important');
            btn.style.setProperty('min-height', '32px', 'important');
            btn.style.setProperty('max-height', '32px', 'important');
            btn.style.setProperty('font-size', '12px', 'important');
            btn.style.setProperty('margin', '0px', 'important');
            btn.style.setProperty('padding', '0 6px', 'important');
          });
        }
      }

      document.querySelectorAll('div, tr, dl, p, li').forEach(function(row) {
        if (row.closest('header') || row.closest('nav') || row.closest('.dataTables_wrapper')) return;
        if (row.children.length === 2) {
          var c1 = row.children[0], c2 = row.children[1];
          var t1 = (c1.textContent || '').replace(/\s+/g, ' ').trim();
          var t2 = (c2.textContent || '').replace(/\s+/g, ' ').trim();
          if (t1.length > 2 && t1.length < 90 && t1.indexOf(':') !== -1 && (t2.length > 0 || c2.querySelector('img, a'))) {
            row.style.setProperty('margin', '0px', 'important');
            row.style.setProperty('padding', '4px 0', 'important');
            row.style.setProperty('width', '100%', 'important');
            row.style.setProperty('max-width', '100%', 'important');
            row.style.setProperty('border-bottom', '1px solid #f1f5f9', 'important');

            c1.style.setProperty('margin', '0px', 'important');
            c1.style.setProperty('padding', '0px', 'important');
            c1.style.setProperty('font-size', '12px', 'important');
            c1.style.setProperty('line-height', '1.2', 'important');
            c1.style.setProperty('color', '#64748b', 'important');

            c2.style.setProperty('margin', '0px', 'important');
            c2.style.setProperty('padding', '0px', 'important');
            c2.style.setProperty('font-size', '12.5px', 'important');
            c2.style.setProperty('line-height', '1.28', 'important');
            c2.style.setProperty('color', '#1e293b', 'important');
            c2.style.setProperty('text-align', 'left', 'important');

            if (t2.length > 0 && t2.length <= 24 && !c2.querySelector('img')) {
              row.style.setProperty('display', 'flex', 'important');
              row.style.setProperty('flex-direction', 'row', 'important');
              row.style.setProperty('align-items', 'baseline', 'important');
              row.style.setProperty('gap', '6px', 'important');
              c1.style.setProperty('width', 'auto', 'important');
              c1.style.setProperty('flex', '0 0 auto', 'important');
              c1.style.setProperty('white-space', 'nowrap', 'important');
              c2.style.setProperty('width', 'auto', 'important');
              c2.style.setProperty('flex', '1 1 auto', 'important');
            } else {
              row.style.setProperty('display', 'flex', 'important');
              row.style.setProperty('flex-direction', 'column', 'important');
              row.style.setProperty('align-items', 'stretch', 'important');
              c1.style.setProperty('display', 'block', 'important');
              c1.style.setProperty('width', '100%', 'important');
              c1.style.setProperty('white-space', 'nowrap', 'important');
              c1.style.setProperty('margin-bottom', '2px', 'important');
              c2.style.setProperty('display', 'block', 'important');
              c2.style.setProperty('width', '100%', 'important');
              c2.style.setProperty('max-width', '100%', 'important');
              c2.style.setProperty('white-space', 'normal', 'important');
            }
          }
        }
      });

      var accList70 = ['Основное', 'Адреса', 'Сертификаты', 'Ответственные', 'Финансы', 'Подтверждения деятельности', 'Прочее'];
      document.querySelectorAll('div, span, h2, h3, h4, a, button').forEach(function(el) {
        if (el.closest('header') || el.closest('nav')) return;
        var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
        if (accList70.indexOf(t) !== -1 && el.children.length === 0) {
          el.style.setProperty('font-size', '12.5px', 'important');
          el.style.setProperty('line-height', '1.2', 'important');
          el.style.setProperty('margin', '0px', 'important');
          el.style.setProperty('padding', '0px', 'important');
          var bar = el.parentElement;
          for (var k = 0; k < 3 && bar && !isRootOrUnsafe(bar); k++) {
            if (bar.offsetHeight > 0 && bar.offsetHeight <= 115 && !bar.querySelector('table') && bar.textContent.indexOf('Код ОО:') === -1) {
              bar.style.setProperty('min-height', '44px', 'important');
              bar.style.setProperty('height', 'auto', 'important');
              bar.style.setProperty('max-height', 'none', 'important');
              bar.style.setProperty('padding-top', '0px', 'important');
              bar.style.setProperty('padding-bottom', '0px', 'important');
              bar.style.setProperty('margin-top', '0px', 'important');
              bar.style.setProperty('margin-bottom', '0px', 'important');
              bar.style.setProperty('display', 'flex', 'important');
              bar.style.setProperty('align-items', 'center', 'important');
            }
            bar = bar.parentElement;
          }
        }
      });
    }

        // v71: Жёсткий перехват ячеек Профиля (Код ОО в строку, длинные поля на 100% ширины) и возврат модалки #loginForm
    document.querySelectorAll('td, th, div, span, dt').forEach(function(cell) {
      if (cell.closest('#nd-lk-modal-backdrop') || cell.closest('header') || cell.closest('nav') || cell.closest('.dataTables_wrapper')) return;
      var t = (cell.textContent || '').replace(/\s+/g, ' ').trim();
      if (t.length > 2 && t.length < 85 && t.slice(-1) === ':' && cell.children.length === 0) {
        var row = cell.parentElement;
        if (row && row.children.length === 2) {
          var valCell = row.children[1];
          var vt = (valCell.textContent || '').replace(/\s+/g, ' ').trim();
          var tbl = row.closest('table');
          if (tbl) tbl.classList.add('nd-prof-tbl-block');
          if (vt.length > 0 && vt.length <= 24 && !valCell.querySelector('img')) {
            row.classList.add('nd-prof-tr-inline');
          } else {
            row.classList.add('nd-prof-tr-stack');
          }
        }
      }
    });

    // 10. Подвал
var elCopy = null;
var elMail1 = null;
document.querySelectorAll('div, p, span, a').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t.indexOf('Министерство образования Оренбургской области') !== -1 && t.length < 90) {
if (!elCopy || t.length < elCopy.textContent.trim().length) elCopy = el;
}
if (t.indexOf('dop_centr@mail.orb.ru') !== -1 && t.length < 90) {
if (!elMail1 || t.length < elMail1.textContent.trim().length) elMail1 = el;
}
});
if (elCopy && elMail1) {
var footerRow = findCommonAncestor(elCopy, elMail1);
if (footerRow && footerRow.children.length >= 2) {
footerRow.classList.add('nd-footer-bottom-row');
compactAncestors(footerRow, 4);
}
}
document.querySelectorAll('div, p, span').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t.indexOf('Навигатор дополнительного образования') !== -1 && t.indexOf('Оренбургской области') !== -1 && t.length < 110) {
var titleBox = el;
while (titleBox.parentElement && !isRootOrUnsafe(titleBox.parentElement) && titleBox.parentElement.textContent.trim().length < 130) {
titleBox = titleBox.parentElement;
}
titleBox.classList.add('nd-footer-title-box');
if (titleBox.parentElement && !isRootOrUnsafe(titleBox.parentElement)) {
titleBox.parentElement.classList.add('nd-footer-root');
}
compactAncestors(titleBox, 4);
}
});
// 11. Кнопка "Наверх"
document.querySelectorAll('button, a, div').forEach(function(el) {
var st = window.getComputedStyle(el);
if (st.position === 'fixed') {
var rect = el.getBoundingClientRect();
if (rect.width > 0 && rect.width <= 70 && rect.right > window.innerWidth - 70 && rect.bottom > window.innerHeight - 120 && (el.textContent || '').trim() === '') {
el.classList.add('nd-scroll-top-btn');
}
}
});
// 12. Плитки в Личном кабинете
if (window.location.pathname.indexOf('/acc') !== -1) {
var cabinetTiles = ['Профиль', 'Дети', 'Сертификаты', 'Заявки', 'Избранное', 'Инвентаризация', 'Мои программы', 'Журналы ДО'];
cabinetTiles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.trim() === title) {
if (el.closest('header') || el.closest('nav')) return;
var grid = findGridContainer(el, 2, 20);
if (grid) {
grid.classList.add('nd-grid-3');
}
}
});
});
}
// 13. Кнопки над таблицами
document.querySelectorAll('a, button').forEach(function(btn) {
if (btn.textContent && (btn.textContent.indexOf('Добавить учащегося') !== -1 || btn.textContent.indexOf('Предоставить доступ') !== -1)) {
if (btn.parentElement && !isRootOrUnsafe(btn.parentElement)) {
btn.parentElement.style.display = 'flex';
btn.parentElement.style.flexWrap = 'wrap';
btn.parentElement.style.gap = '8px';
}
btn.style.flex = '1 1 auto';
btn.style.maxWidth = '100%';
}
});
}
function adaptOrgProfilePage() {
  if (document.querySelector('.filters-order')) return;
  var path = window.location.pathname.toLowerCase();
  var isHome = (path === '/' || path === '/home' || path === '/home/index');
  var isCabinet = !isHome && (
      path.indexOf('/org/') !== -1 ||
      path.indexOf('/programs') !== -1 ||
      path.indexOf('/acc/') !== -1 ||
      path.indexOf('/phis/') !== -1 ||
      document.querySelector('.profile-container') ||
      document.querySelector('.programs-container') ||
      document.getElementById('page_filter_form')
  );

  if (!isCabinet) return;

  var cabStyleId = 'nd-cabinet-safe-v103';
  var oldIds = new Array('nd-cabinet-safe-v79', 'nd-cabinet-safe-v80', 'nd-cabinet-safe-v81', 'nd-cabinet-safe-v82', 'nd-cabinet-safe-v83', 'nd-cabinet-safe-v84', 'nd-cabinet-safe-v85', 'nd-cabinet-safe-v86', 'nd-cabinet-safe-v87', 'nd-cabinet-safe-v88', 'nd-cabinet-safe-v89', 'nd-cabinet-safe-v90', 'nd-cabinet-safe-v91', 'nd-cabinet-safe-v92', 'nd-cabinet-safe-v93', 'nd-cabinet-safe-v94', 'nd-cabinet-safe-v95', 'nd-cabinet-safe-v96', 'nd-cabinet-safe-v97', 'nd-cabinet-safe-v98', 'nd-cabinet-safe-v99', 'nd-cabinet-safe-v100', 'nd-cabinet-safe-v101', 'nd-cabinet-safe-v102');
  oldIds.forEach(function(id) {
    var old = document.getElementById(id);
    if (old) old.remove();
  });

  if (!document.getElementById(cabStyleId)) {
    var gs = document.createElement('style');
    gs.id = cabStyleId;
    var NL = String.fromCharCode(10);
    var rules = new Array(
      'body .white-header-block, body #searchForm, body section.search, body .nd-search-hero-box, body .menu-logged-container, body .hide-sidebar { display: none !important; height: 0 !important; width: 0 !important; margin: 0 !important; padding: 0 !important; overflow: hidden !important; }',
      'body section.programs, body section.profile, body section.account { padding-top: 6px !important; padding-bottom: 6px !important; margin-top: 0px !important; margin-bottom: 0px !important; min-height: 0px !important; }',
      'body section.programs > .container-max-width, body section.profile > .container-max-width, body section.account > .container-max-width { padding-top: 0px !important; padding-bottom: 0px !important; margin-top: 0px !important; margin-bottom: 0px !important; min-height: 0px !important; }',

      'body p.breadcrumbs, body .breadcrumbs { display: flex !important; flex-wrap: wrap !important; align-items: center !important; gap: 5px !important; margin: 2px 0 8px 0 !important; padding: 0 4px !important; font-size: 12px !important; line-height: 1.3 !important; width: 100% !important; box-sizing: border-box !important; }',
      'body p.breadcrumbs a, body .breadcrumbs a { display: inline !important; font-size: 12px !important; line-height: 1.3 !important; margin: 0 !important; padding: 0 !important; }',
      'body p.breadcrumbs img.right_arrow, body .breadcrumbs img { display: inline-block !important; width: 8px !important; height: 8px !important; max-width: 8px !important; max-height: 8px !important; margin: 0 2px !important; vertical-align: middle !important; flex-shrink: 0 !important; }',

      'body .profile-container, body .programs-container { padding: 4px 10px 8px 10px !important; margin: 0 !important; width: 100% !important; max-width: 100% !important; min-height: 0px !important; box-sizing: border-box !important; overflow-x: hidden !important; }',
      'body .profile-container h1 { font-size: 15px !important; line-height: 1.25 !important; margin: 2px 0 8px 0 !important; padding-left: 0 !important; font-weight: 700 !important; }',
      'body .programs-container > h1, body .programs-container > h5 { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',

      'body .programs-container .tab-pane > h3, body .programs-container .tab-pane > div > h3, body .programs-container h3 { font-size: 14px !important; line-height: 1.25 !important; margin: 6px 0 6px 4px !important; padding: 0 !important; font-weight: 700 !important; }',
      'body .programs-container .tab-pane > a.yellow-button, body .programs-container .tab-pane > div > a.yellow-button, body .programs-container .tab-pane > button.yellow-button, body .programs-container .tab-pane > div > button.yellow-button { margin-left: 4px !important; }',

      'body .programs-container .alert { font-size: 11.5px !important; line-height: 1.25 !important; padding: 6px 10px !important; margin: 6px 0 8px 0 !important; border-radius: 8px !important; }',
      'body .programs-container .alert * { font-size: 11.5px !important; line-height: 1.25 !important; margin: 0 !important; }',

      'body .programs-container #archive_modal_show, body .programs-container a.yellow-button, body .programs-container a.red-button, body .programs-container button.red-button { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; max-width: 100% !important; height: 32px !important; min-height: 32px !important; padding: 0 14px !important; font-size: 12px !important; border-radius: 8px !important; margin-top: 4px !important; margin-bottom: 6px !important; }',

      'body .programs-container ul.nav.nav-pills { display: flex !important; flex-wrap: wrap !important; align-items: center !important; gap: 6px !important; margin: 6px 0 10px 0 !important; padding: 8px !important; width: 100% !important; height: auto !important; min-height: 0 !important; max-height: none !important; background: #ffffff !important; border-radius: 10px !important; border: 1px solid #dce3ea !important; box-sizing: border-box !important; overflow: visible !important; }',
      'body .programs-container ul.nav.nav-pills > li { float: none !important; margin: 0 !important; padding: 0 !important; flex: 0 0 auto !important; height: auto !important; min-height: 0 !important; }',
      'body .programs-container ul.nav.nav-pills > li > a { display: inline-block !important; padding: 6px 9px !important; font-size: 11.5px !important; line-height: 1.2 !important; border-radius: 8px !important; white-space: nowrap !important; height: auto !important; min-height: 0 !important; }',

      'body .profile-container .btn-top-links { display: flex !important; gap: 8px !important; margin: 0 0 6px 0 !important; width: 100% !important; box-sizing: border-box !important; }',
      'body .profile-container .btn-top-links a { flex: 1 1 0 !important; height: 34px !important; min-height: 34px !important; padding: 0 10px !important; font-size: 12.5px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; border-radius: 8px !important; }',

      'body .org3.program_entry.grid, body .org3, body .program_entry.grid { display: block !important; position: static !important; width: 100% !important; max-width: 100% !important; height: auto !important; margin: 0 !important; padding: 0 4px !important; background: transparent !important; grid-template-columns: none !important; box-sizing: border-box !important; }',
      'body .org3 .grid-item, body .program_entry .grid-item { display: block !important; position: static !important; top: auto !important; left: auto !important; transform: none !important; width: 100% !important; max-width: 100% !important; float: none !important; padding: 0 !important; margin: 0 0 6px 0 !important; min-height: 0 !important; height: auto !important; max-height: none !important; background: transparent !important; box-sizing: border-box !important; }',
      'body .org3 .panel, body .program_entry .panel { display: block !important; position: relative !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; max-height: none !important; border-radius: 10px !important; border: 1px solid #dce3ea !important; background: #ffffff !important; box-shadow: 0 1px 3px rgba(0,0,0,0.05) !important; overflow: hidden !important; box-sizing: border-box !important; }',
      'body .org3 .panel-heading, body .program_entry .panel-heading { display: flex !important; align-items: center !important; justify-content: space-between !important; position: relative !important; width: 100% !important; max-width: 100% !important; float: none !important; padding: 5px 38px 5px 12px !important; margin: 0 !important; min-height: 34px !important; height: auto !important; max-height: none !important; font-size: 13.5px !important; font-weight: 600 !important; line-height: 1.25 !important; text-align: left !important; cursor: pointer !important; box-sizing: border-box !important; background: #ffffff !important; border-bottom: none !important; }',

'body .org3 .panel-heading::after, body .program_entry .panel-heading::after { position: absolute !important; right: 14px !important; left: auto !important; top: 50% !important; transform: translateY(-50%) !important; margin: 0 !important; padding: 0 !important; line-height: 1 !important; }',
'body .org3 .panel-body.collapse:not(.in):not(.show), body .program_entry .panel-body.collapse:not(.in):not(.show) { display: none !important; height: 0 !important; padding: 0 !important; margin: 0 !important; overflow: hidden !important; }',
'body .org3 .panel-body.in, body .program_entry .panel-body.in, body .org3 .panel-body.show, body .program_entry .panel-body.show { display: block !important; position: static !important; clear: both !important; width: 100% !important; max-width: 100% !important; padding: 8px 12px 12px 12px !important; min-height: 0 !important; height: auto !important; max-height: none !important; overflow: visible !important; border-top: 1px solid #eef1f4 !important; box-sizing: border-box !important; }',
'body dl.dl-horizontal.org2 { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; box-sizing: border-box !important; }',
'body dl.dl-horizontal.org2 dt { display: block !important; float: none !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 7px 2px 2px 2px !important; text-align: center !important; color: #7d8590 !important; font-size: 11.5px !important; font-weight: 500 !important; line-height: 1.2 !important; white-space: normal !important; box-sizing: border-box !important; }',
'body dl.dl-horizontal.org2 dt span { display: block !important; width: 100% !important; text-align: center !important; font-size: 11.5px !important; }',
'body dl.dl-horizontal.org2 dd { display: block !important; float: none !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 2px 8px 2px !important; text-align: left !important; color: #1f2328 !important; font-size: 13px !important; line-height: 1.3 !important; border-bottom: 1px solid #eef1f4 !important; white-space: normal !important; overflow-wrap: anywhere !important; word-break: break-word !important; box-sizing: border-box !important; }',
'body dl.dl-horizontal.org2 dd img, body .image-preview-box img { max-width: 220px !important; width: 100% !important; height: auto !important; border-radius: 8px !important; display: block !important; margin: 4px auto !important; }',
'body .programs-container .tab-content, body .programs-container .tab-pane, body .programs-container .content-create-page { width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; min-height: 0 !important; box-sizing: border-box !important; }',
'body .programs-container .tab-pane > br, body .programs-container .content-create-page > br, body .programs-container .table-loading, body .programs-container .loading-list-box { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
'body .programs-container .table-wrap-account { display: block !important; width: 100% !important; max-width: 100% !important; margin: 4px 0 0 0 !important; padding: 0 !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_wrapper { width: 100% !important; max-width: 100% !important; margin-top: 4px !important; padding-top: 0 !important; min-height: 0 !important; }',
'body .programs-container .dataTables_wrapper .row { display: block !important; margin: 0 !important; width: 100% !important; max-width: 100% !important; min-height: 0 !important; }',
'body .programs-container .dataTables_wrapper .row > div { display: block !important; padding: 0 !important; margin: 0 !important; width: 100% !important; max-width: 100% !important; float: none !important; text-align: left !important; min-height: 0 !important; }',
'body .programs-container .dataTables_length { padding-left: 4px !important; margin: 4px 0 6px 0 !important; text-align: left !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_filter { width: 100% !important; max-width: 100% !important; float: none !important; text-align: left !important; margin: 4px 0 8px 0 !important; padding: 0 0 0 4px !important; box-sizing: border-box !important; overflow: hidden !important; }',
'body .programs-container .dataTables_filter label { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; gap: 6px !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; font-size: 13px !important; font-weight: 500 !important; white-space: nowrap !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_filter input[type="search"], body .programs-container .dataTables_filter input { flex: 1 1 auto !important; width: 100% !important; max-width: 100% !important; min-width: 0px !important; height: 34px !important; min-height: 34px !important; margin: 0 !important; padding: 4px 10px !important; font-size: 14px !important; border-radius: 8px !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_scroll, body .programs-container .dataTables_scrollHead, body .programs-container .dataTables_scrollBody, body .programs-container .table-responsive { width: 100% !important; max-width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; padding-left: 0 !important; padding-right: 0 !important; box-sizing: border-box !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
'body .programs-container .dataTables_scrollHeadInner { width: 100% !important; max-width: none !important; padding-right: 0 !important; }',
'body .programs-container table.dataTable, body .programs-container table.table, body .programs-container table.datatable { margin: 0 !important; border-collapse: collapse !important; box-sizing: border-box !important; }',
'body .programs-container table th, body .programs-container table td { padding: 7px 6px !important; font-size: 12px !important; line-height: 1.25 !important; vertical-align: middle !important; box-sizing: border-box !important; }',
'body .programs-container table thead tr:nth-child(2) { display: none !important; }',
'body .programs-container table td:last-child .but, body .programs-container table td:last-child .button-group { display: inline-flex !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: flex-end !important; gap: 5px !important; width: auto !important; max-width: none !important; margin: 0 !important; padding: 0 !important; }',
'body .programs-container table td:last-child .but > a, body .programs-container table td:last-child .but > button, body .programs-container table td:last-child .button-group > a, body .programs-container table td:last-child .button-group > button, body .programs-container table td:last-child > a, body .programs-container table td:last-child > button { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 35px !important; min-width: 35px !important; max-width: 35px !important; height: 35px !important; min-height: 35px !important; max-height: 35px !important; padding: 0 !important; margin: 0 !important; gap: 0px !important; font-size: 0px !important; line-height: 0 !important; text-indent: 0px !important; border-radius: 8px !important; overflow: hidden !important; flex-shrink: 0 !important; }',
'body .programs-container table td:last-child a i, body .programs-container table td:last-child button i, body .programs-container table td:last-child a span, body .programs-container table td:last-child button span { font-size: 15px !important; line-height: 1 !important; margin: 0 auto !important; padding: 0 !important; display: block !important; }',
'body .programs-container table td:last-child a img, body .programs-container table td:last-child button img, body .programs-container table td:last-child a svg, body .programs-container table td:last-child button svg { width: 16px !important; height: 16px !important; max-width: 16px !important; max-height: 16px !important; margin: 0 auto !important; padding: 0 !important; display: block !important; }',
'body .programs-container table td:last-child .nd-btn-grid-3x2 { display: inline-grid !important; grid-template-columns: repeat(3, 35px) !important; gap: 5px !important; justify-content: end !important; align-items: center !important; width: auto !important; }',
'body .programs-container table td:last-child .nd-btn-grid-2x2 { display: inline-grid !important; grid-template-columns: repeat(2, 35px) !important; gap: 5px !important; justify-content: end !important; align-items: center !important; width: auto !important; }',
'body .programs-container .dataTables_info { display: block !important; width: 100% !important; max-width: 100% !important; float: none !important; text-align: center !important; margin: 8px 0 4px 0 !important; padding: 0 !important; font-size: 11.5px !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_paginate { display: flex !important; justify-content: center !important; align-items: center !important; width: 100% !important; max-width: 100% !important; float: none !important; text-align: center !important; margin: 2px 0 8px 0 !important; padding: 0 !important; box-sizing: border-box !important; }',
'body .programs-container .dataTables_paginate ul.pagination { display: inline-flex !important; flex-wrap: wrap !important; justify-content: center !important; align-items: center !important; gap: 3px !important; margin: 0 auto !important; padding: 0 !important; float: none !important; }',
'body .programs-container .dataTables_paginate ul.pagination > li > a, body .programs-container .dataTables_paginate ul.pagination > li > span { padding: 5px 9px !important; font-size: 12px !important; line-height: 1.2 !important; margin: 0 !important; }'
);
gs.textContent = rules.join(NL);
document.head.appendChild(gs);
}
if (!window.__ndCollapseBoundV2) {
window.__ndCollapseBoundV2 = true;
document.addEventListener('click', function(ev) {
var heading = ev.target.closest('.org3 .panel-heading, .program_entry .panel-heading');
if (!heading) return;
var panel = heading.closest('.panel');
if (!panel) return;
var body = panel.querySelector('.panel-body');
if (!body) return;
ev.preventDefault();
ev.stopPropagation();
var isOpen = body.classList.contains('in') || body.classList.contains('show');
if (!isOpen) {
body.classList.add('in');
body.classList.add('show');
body.style.setProperty('display', 'block', 'important');
body.style.setProperty('height', 'auto', 'important');
heading.classList.remove('collapsed');
} else {
body.classList.remove('in');
body.classList.remove('show');
body.style.setProperty('display', 'none', 'important');
body.style.setProperty('height', '0px', 'important');
heading.classList.add('collapsed');
}
}, true);
}
try {
document.querySelectorAll('.org3, .program_entry.grid, .org3 .grid-item, .program_entry .grid-item, .org3 .panel, .program_entry .panel, .org3 .panel-heading, .program_entry .panel-heading').forEach(function(el) {
var isHeading = el.classList.contains('panel-heading');
var isPanel = el.classList.contains('panel');
var isGridItem = el.classList.contains('grid-item');
el.style.setProperty('position', (isHeading || isPanel) ? 'relative' : 'static', 'important');
el.style.setProperty('top', 'auto', 'important');
el.style.setProperty('left', 'auto', 'important');
el.style.setProperty('transform', 'none', 'important');
el.style.setProperty('float', 'none', 'important');
el.style.setProperty('width', '100%', 'important');
el.style.setProperty('max-width', '100%', 'important');
el.style.setProperty('margin-left', '0px', 'important');
el.style.setProperty('margin-right', '0px', 'important');
el.style.setProperty('box-sizing', 'border-box', 'important');
el.style.setProperty('display', isHeading ? 'flex' : 'block', 'important');
el.style.setProperty('min-height', isHeading ? '34px' : '0px', 'important');
el.style.setProperty('height', 'auto', 'important');
if (isGridItem) {
el.style.setProperty('margin-bottom', '6px', 'important');
}
});
} catch (e1) {}
try {
var progCont = document.querySelector('.programs-container');
if (progCont) {
progCont.querySelectorAll('.table-wrap-account').forEach(function(tw) {
tw.style.setProperty('display', 'block', 'important');
tw.style.setProperty('overflow-x', 'auto', 'important');
});
progCont.querySelectorAll('.dataTables_wrapper, .table-wrap-account').forEach(function(wrap) {
var headTbl = wrap.querySelector('.dataTables_scrollHead table');
var bodyTbl = wrap.querySelector('.dataTables_scrollBody table') || wrap.querySelector('table.dataTable') || wrap.querySelector('table.datatable') || wrap.querySelector('table.table');
var refTbl = headTbl || bodyTbl;
if (!refTbl) return;
var refHeadTr = refTbl.querySelector('thead tr');
if (!refHeadTr) return;
var ths = Array.from(refHeadTr.children);
var archiveIdx = -1;
var nameIdx = -1;
var periodIdx = -1;
var ageIdx = -1;
var firstHeaderTxt = ths[0] ? (ths[0].textContent || '').replace(/\s+/g, ' ').trim() : '';
var isDatesTable = (firstHeaderTxt.indexOf('Дата начала') !== -1);
var isTemplateTable = (refTbl.id === 'datatable_sch_templates_schedule') || (ths.length >= 6 && !isDatesTable);
ths.forEach(function(th, idx) {
var txt = (th.textContent || '').replace(/\s+/g, ' ').trim();
if (txt === 'Архив') archiveIdx = idx;
if (txt.indexOf('Наименование') !== -1) nameIdx = idx;
if (txt.indexOf('Сроки') !== -1) periodIdx = idx;
if (txt.indexOf('Возраст') !== -1) ageIdx = idx;
});
var tables = new Array();
if (headTbl) tables.push(headTbl);
if (bodyTbl && tables.indexOf(bodyTbl) === -1) tables.push(bodyTbl);
tables.forEach(function(tbl) {
if (isDatesTable) {
  wrap.style.setProperty('width', '100%', 'important');
  wrap.style.setProperty('max-width', '100%', 'important');
  wrap.style.setProperty('min-width', '0px', 'important');
  wrap.style.setProperty('box-sizing', 'border-box', 'important');
  tbl.style.setProperty('display', 'table', 'important');
  tbl.style.setProperty('width', '100%', 'important');
  tbl.style.setProperty('min-width', '0px', 'important');
  tbl.style.setProperty('max-width', '100%', 'important');
  tbl.style.setProperty('table-layout', 'fixed', 'important');
} else {
tbl.style.setProperty('display', 'table', 'important');
tbl.style.setProperty('width', 'max-content', 'important');
tbl.style.setProperty('min-width', '100%', 'important');
tbl.style.setProperty('table-layout', 'auto', 'important');
}
tbl.querySelectorAll('tr').forEach(function(tr) {
if (tr.querySelector('input, select')) {
tr.style.setProperty('display', 'none', 'important');
return;
}
var cells = Array.from(tr.children);
if (archiveIdx !== -1 && cells[archiveIdx]) {
cells[archiveIdx].style.setProperty('display', 'none', 'important');
}
if (isTemplateTable) {
cells.forEach(function(c, ci) {
if (ci < cells.length - 1) {
c.style.setProperty('min-width', '110px', 'important');
c.style.setProperty('max-width', '130px', 'important');
c.style.setProperty('white-space', 'normal', 'important');
c.style.setProperty('font-size', '11px', 'important');
c.style.setProperty('text-align', 'center', 'important');
}
});
} else if (!isDatesTable) {
if (nameIdx !== -1 && cells[nameIdx]) {
cells[nameIdx].style.setProperty('min-width', '160px', 'important');
cells[nameIdx].style.setProperty('width', '160px', 'important');
cells[nameIdx].style.setProperty('white-space', 'normal', 'important');
}
if (periodIdx !== -1 && cells[periodIdx]) {
cells[periodIdx].style.setProperty('min-width', '78px', 'important');
cells[periodIdx].style.setProperty('width', '78px', 'important');
cells[periodIdx].style.setProperty('font-size', '11px', 'important');
cells[periodIdx].style.setProperty('white-space', 'normal', 'important');
}
if (ageIdx !== -1 && cells[ageIdx]) {
cells[ageIdx].style.setProperty('min-width', '54px', 'important');
cells[ageIdx].style.setProperty('width', '54px', 'important');
cells[ageIdx].style.setProperty('max-width', '54px', 'important');
cells[ageIdx].style.setProperty('text-align', 'center', 'important');
cells[ageIdx].style.setProperty('white-space', 'nowrap', 'important');
}
}
var lastCell = tr.lastElementChild;
if (!lastCell) return;
if (isDatesTable) {
  var firstCell = tr.firstElementChild;
  if (firstCell) {
    firstCell.style.setProperty('width', 'auto', 'important');
    firstCell.style.setProperty('min-width', '0px', 'important');
    firstCell.style.setProperty('max-width', 'none', 'important');
  }
  lastCell.style.setProperty('display', 'table-cell', 'important');
  lastCell.style.setProperty('visibility', 'visible', 'important');
  lastCell.style.setProperty('width', '96px', 'important');
  lastCell.style.setProperty('min-width', '96px', 'important');
  lastCell.style.setProperty('max-width', '96px', 'important');
  lastCell.style.setProperty('text-align', 'right', 'important');
  lastCell.style.setProperty('white-space', 'nowrap', 'important');
  lastCell.style.setProperty('padding-right', '6px', 'important');
  lastCell.style.setProperty('opacity', '1', 'important');
Array.from(lastCell.querySelectorAll('.but, .button-group, a, button')).forEach(function(b) {
  if (!b.closest('.modal')) {
    b.style.setProperty('display', 'inline-flex', 'important');
    b.style.setProperty('visibility', 'visible', 'important');
    b.style.setProperty('opacity', '1', 'important');
  }
});
} else {
lastCell.style.setProperty('display', 'table-cell', 'important');
lastCell.style.setProperty('visibility', 'visible', 'important');
lastCell.style.setProperty('opacity', '1', 'important');
lastCell.style.setProperty('min-width', isTemplateTable ? '96px' : '125px', 'important');
lastCell.style.setProperty('width', isTemplateTable ? '96px' : '125px', 'important');
lastCell.style.setProperty('text-align', 'right', 'important');
lastCell.style.setProperty('white-space', 'nowrap', 'important');
lastCell.style.setProperty('padding-right', '16px', 'important');
}
if (tr.parentElement && tr.parentElement.tagName === 'TBODY') {
var btnBox = lastCell.querySelector('.but, .button-group') || lastCell;
var directBtns = Array.from(btnBox.children).filter(function(el) {
if (el.tagName !== 'A' && el.tagName !== 'BUTTON') return false;
if (el.closest('.modal')) return false;
var inlineStyle = (el.getAttribute('style') || '').toLowerCase();
if (inlineStyle.indexOf('display: none') !== -1 || inlineStyle.indexOf('display:none') !== -1) return false;
if (el.classList.contains('hide') || el.classList.contains('hidden')) return false;
return true;
});
if (directBtns.length >= 5) {
btnBox.classList.remove('btn-flex');
btnBox.classList.add('nd-btn-grid-3x2');
btnBox.style.setProperty('display', 'inline-grid', 'important');
} else if (directBtns.length === 4 && isTemplateTable) {
btnBox.classList.remove('btn-flex');
btnBox.classList.add('nd-btn-grid-2x2');
btnBox.style.setProperty('display', 'inline-grid', 'important');
}
}
});
});
});
}
} catch (e2) {}
try {
document.querySelectorAll('dl.dl-horizontal.org2 dt').forEach(function(dt) {
if (dt.dataset.ndDone === '1') return;
dt.dataset.ndDone = '1';
var dd = dt.nextElementSibling;
if (!dd || dd.tagName !== 'DD') return;
var dtText = (dt.textContent || '').replace(/\s+/g, ' ').trim();
var ddText = (dd.textContent || '').replace(/\s+/g, ' ').trim();
if (!dd.querySelector('img') && dtText.length <= 22 && ddText.length <= 24 && ddText.indexOf('http') === -1) {
dt.style.setProperty('display', 'inline-block', 'important');
dt.style.setProperty('width', 'auto', 'important');
dt.style.setProperty('margin-right', '6px', 'important');
dt.style.setProperty('text-align', 'left', 'important');
dd.style.setProperty('display', 'inline-block', 'important');
dd.style.setProperty('width', 'calc(100% - 140px)', 'important');
dd.style.setProperty('min-width', '120px', 'important');
dd.style.setProperty('font-weight', '600', 'important');
}
});
} catch (e3) {}
}
  try {
    var st = document.getElementById("nd-final-v109") || document.createElement("style");
    st.id = "nd-final-v109";
    st.textContent = "body .org3, body .program_entry, body .org3 .grid-item, body .program_entry .grid-item, body .org3 .panel, body .program_entry .panel, body [id^=\"view_grp_\"] { height: auto !important; max-height: none !important; overflow: visible !important; position: static !important; } body .org3 .panel, body .program_entry .panel, body [id^=\"view_grp_\"] { position: relative !important; margin-bottom: 6px !important; } body .org3 .panel-heading::after, body .program_entry .panel-heading::after, body [id^=\"view_grp_\"] .panel-heading::after { position: absolute !important; right: 14px !important; left: auto !important; top: 50% !important; bottom: auto !important; margin: 0 !important; padding: 0 !important; transform: translateY(-50%) !important; display: flex !important; align-items: center !important; justify-content: center !important; } #datatable_wrapper, #datatable_sch_templates_schedule_wrapper { width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; box-sizing: border-box !important; } #datatable_wrapper .row, #datatable_sch_templates_schedule_wrapper .row { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; } #datatable_wrapper .row > div, #datatable_sch_templates_schedule_wrapper .row > div { display: block !important; float: none !important; width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; } #datatable_filter, #datatable_sch_templates_schedule_filter { display: block !important; width: calc(100vw - 44px) !important; max-width: 100% !important; float: none !important; padding: 0 10px !important; margin: 4px 0 8px 0 !important; box-sizing: border-box !important; } #datatable_filter label, #datatable_sch_templates_schedule_filter label { display: flex !important; align-items: center !important; gap: 6px !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; box-sizing: border-box !important; } #datatable_filter input, #datatable_sch_templates_schedule_filter input { flex: 1 1 auto !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; box-sizing: border-box !important; } #datatable_wrapper .dataTables_scroll, #datatable_wrapper .dataTables_scrollHead, #datatable_wrapper .dataTables_scrollBody { display: block !important; width: 100% !important; max-width: 100% !important; overflow: visible !important; } #datatable_wrapper .dataTables_scrollHeadInner, #datatable_wrapper table, #datatable { display: table !important; width: 100% !important; min-width: 100% !important; max-width: 100% !important; table-layout: auto !important; box-sizing: border-box !important; } #datatable_wrapper th:first-child, #datatable_wrapper td:first-child, #datatable th:first-child, #datatable td:first-child { width: 110px !important; min-width: 110px !important; max-width: 110px !important; text-align: left !important; } #datatable_wrapper th:last-child, #datatable_wrapper td:last-child, #datatable th:last-child, #datatable td:last-child { display: table-cell !important; visibility: visible !important; width: auto !important; text-align: right !important; padding-right: 10px !important; } #datatable_sch_templates_schedule_wrapper .dataTables_scroll, #datatable_sch_templates_schedule_wrapper .dataTables_scrollBody, #datatable_sch_templates_schedule_wrapper .table-responsive, #activeTemplates .table-wrap-account { display: block !important; width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; } #datatable_sch_templates_schedule_wrapper table, #datatable_sch_templates_schedule { width: max-content !important; min-width: 100% !important; table-layout: auto !important; } #datatable_sch_templates_schedule th, #datatable_sch_templates_schedule td { min-width: 85px !important; max-width: 115px !important; white-space: normal !important; word-break: break-word !important; font-size: 11px !important; padding: 6px 4px !important; text-align: center !important; } #datatable_sch_templates_schedule th:first-child, #datatable_sch_templates_schedule td:first-child { min-width: 130px !important; max-width: 150px !important; text-align: left !important; } #datatable_sch_templates_schedule th:last-child, #datatable_sch_templates_schedule td:last-child { display: table-cell !important; visibility: visible !important; opacity: 1 !important; min-width: 92px !important; width: 92px !important; text-align: right !important; white-space: nowrap !important; padding-right: 8px !important; } #datatable_sch_templates_schedule td:last-child .button-group, #datatable_sch_templates_schedule td:last-child .but { display: inline-grid !important; grid-template-columns: repeat(2, 34px) !important; gap: 4px !important; justify-content: end !important; } #datatable_info, #datatable_paginate, #datatable_sch_templates_schedule_info, #datatable_sch_templates_schedule_paginate { display: flex !important; justify-content: center !important; align-items: center !important; width: calc(100vw - 44px) !important; max-width: 100% !important; float: none !important; margin: 6px 0 2px 0 !important; padding: 0 !important; text-align: center !important; box-sizing: border-box !important; }";
    if (!st.parentNode) if (!st.parentNode) document.head.appendChild(st);
    document.querySelectorAll(".org3, .program_entry, .org3 .grid-item, .program_entry .grid-item, .org3 .panel, .program_entry .panel, [id^=\"view_grp_\"]").forEach(function(el) { el.style.setProperty("height", "auto", "important"); el.style.setProperty("max-height", "none", "important"); el.style.setProperty("overflow", "visible", "important"); var h = el.querySelector(":scope > .panel-heading"); if (h) { h.style.setProperty("display", "flex", "important"); h.style.setProperty("align-items", "center", "important"); h.style.setProperty("justify-content", "space-between", "important"); h.style.setProperty("position", "relative", "important"); h.style.setProperty("min-height", "34px", "important"); h.style.setProperty("padding", "0 42px 0 14px", "important"); h.style.setProperty("margin", "0px", "important"); h.style.setProperty("line-height", "1.2", "important"); } });
    if (!window.__ndFinalClick109) { window.__ndFinalClick109 = true; document.addEventListener("click", function(e) { var h = e.target.closest(".org3 .panel-heading, .program_entry .panel-heading, [id^=\"view_grp_\"] .panel-heading"); if (h) { var p = h.closest(".panel") || h.parentElement; var b = p ? p.querySelector(".panel-body") : null; if (b) { e.preventDefault(); e.stopPropagation(); var open = b.classList.contains("in") || b.style.display === "block"; b.classList.toggle("in", !open); b.classList.toggle("show", !open); b.style.setProperty("display", !open ? "block" : "none", "important"); b.style.setProperty("height", !open ? "auto" : "0px", "important"); b.style.setProperty("visibility", !open ? "visible" : "hidden", "important"); p.style.setProperty("height", "auto", "important"); if (p.parentElement) p.parentElement.style.setProperty("height", "auto", "important"); h.classList.toggle("collapsed", open); } return; } if (e.target.closest(".nav-pills a")) setTimeout(adaptOrgProfilePage, 150); }, true); }
    document.querySelectorAll("#datatable_wrapper col, #datatable col").forEach(function(c) { c.removeAttribute("style"); });
    document.querySelectorAll("#datatable_wrapper .dataTables_scrollHeadInner, #datatable_wrapper table, #datatable").forEach(function(e) { e.style.setProperty("display", "table", "important"); e.style.setProperty("width", "100%", "important"); e.style.setProperty("min-width", "100%", "important"); e.style.setProperty("table-layout", "auto", "important"); });
    document.querySelectorAll("#datatable_wrapper tr, #datatable tr").forEach(function(r) { if (r.firstElementChild) { r.firstElementChild.style.setProperty("width", "110px", "important"); r.firstElementChild.style.setProperty("min-width", "110px", "important"); } if (r.lastElementChild) { r.lastElementChild.style.setProperty("display", "table-cell", "important"); r.lastElementChild.style.setProperty("visibility", "visible", "important"); r.lastElementChild.style.setProperty("width", "auto", "important"); r.lastElementChild.style.setProperty("text-align", "right", "important"); r.lastElementChild.style.setProperty("padding-right", "10px", "important"); } });
    var tpl = document.getElementById("datatable_sch_templates_schedule");
    if (tpl) { var p = tpl.parentElement; while (p && p !== document.body) { if (p.id === "datatable_sch_templates_schedule_wrapper" || p.classList.contains("tab-pane") || p.classList.contains("table-wrap-account")) { p.style.setProperty("width", "100%", "important"); p.style.setProperty("max-width", "100%", "important"); p.style.setProperty("overflow-x", "auto", "important"); } p = p.parentElement; } }
  } catch(e109) {}

function adaptProgramsListPage() {
  if (document.querySelector('.filters-order .bootstrap-select.open, body > .datepicker')) return;
  var filterForm = document.getElementById('page_filter_form');
  var ajaxDt = document.getElementById('ajax_dt');
  if (!filterForm && !ajaxDt) return;

  var oldSt = document.getElementById('nd-programs-list-fix-v76');
  if (oldSt) oldSt.remove();

  var styleId = 'nd-programs-list-fix-v77';
  if (true) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent = [
      'body .nd-prog-section { padding-top: 4px !important; padding-bottom: 4px !important; margin-top: 0 !important; margin-bottom: 0 !important; min-height: 0 !important; height: auto !important; }',
      'body .nd-prog-section .breadcrumbs { margin: 0 0 6px 0 !important; padding: 0 !important; font-size: 12px !important; }',
      'body .nd-prog-section h1 { font-size: 16px !important; line-height: 1.25 !important; margin: 4px 0 10px 0 !important; }',
      'body #page_filter_form { display: grid !important; grid-template-columns: 1fr 1fr !important; column-gap: 8px !important; row-gap: 8px !important; width: 100% !important; margin: 0 0 12px 0 !important; padding: 0 !important; }',
      'body #page_filter_form .btn-group { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; padding: 0 !important; float: none !important; }',
      'body #page_filter_form .bootstrap-select.form-control { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; height: 36px !important; min-height: 36px !important; padding: 0 !important; margin: 0 !important; border: none !important; background: transparent !important; box-shadow: none !important; }',
      'body #page_filter_form .bootstrap-select > .dropdown-toggle, body #page_filter_form select { display: flex !important; align-items: center !important; justify-content: space-between !important; width: 100% !important; max-width: 100% !important; min-width: 100% !important; height: 36px !important; min-height: 36px !important; padding: 4px 24px 4px 10px !important; margin: 0 !important; font-size: 12px !important; line-height: 1.2 !important; border-radius: 8px !important; box-sizing: border-box !important; }',
      'body #page_filter_form .filter-option, body #page_filter_form .filter-option-inner, body #page_filter_form .filter-option-inner-inner { width: 100% !important; font-size: 12px !important; text-align: left !important; white-space: nowrap !important; overflow: hidden !important; text-overflow: ellipsis !important; }',
      'body #page_filter_form .bs-caret { position: absolute !important; right: 8px !important; top: 50% !important; transform: translateY(-50%) !important; }',
      'body #page_filter_form > button, body #page_filter_form > input[type="submit"], body #page_filter_form > .nd-prog-submit-wrap { grid-column: 1 / -1 !important; justify-self: start !important; width: auto !important; max-width: 100% !important; margin: 6px 0 0 0 !important; padding: 0 !important; }',
      'body #page_filter_form > button, body #page_filter_form > input[type="submit"], body #page_filter_form > .nd-prog-submit-wrap button, body #page_filter_form > .nd-prog-submit-wrap input[type="submit"] { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; min-width: 132px !important; height: 36px !important; min-height: 36px !important; padding: 0 18px !important; font-size: 13px !important; font-weight: 500 !important; line-height: 1 !important; white-space: nowrap !important; word-break: normal !important; border-radius: 8px !important; margin: 0 !important; }',
      'body #autoLoadListContainer { margin-top: 6px !important; margin-bottom: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; min-height: 0 !important; height: auto !important; }',
      'body #autoLoadListContainer > br, body #autoLoadListContainer .loading-list-box, body #autoLoadListContainer .content-create-page > h1:empty, body #autoLoadListContainer .content-create-page > h4.page-header { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
      'body #autoLoadListContainer .content-create-page { padding: 0 !important; margin: 0 !important; min-height: 0 !important; height: auto !important; background: transparent !important; }',
      'body .dataTables_length { margin: 4px 0 6px 0 !important; font-size: 12.5px !important; }',
      'body .dataTables_filter { width: 100% !important; max-width: 100% !important; float: none !important; text-align: left !important; margin: 4px 0 8px 0 !important; }',
      'body .dataTables_filter label { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; gap: 8px !important; width: 100% !important; margin: 0 !important; font-size: 13px !important; font-weight: 500 !important; white-space: nowrap !important; }',
      'body .dataTables_filter input { flex: 1 1 auto !important; width: auto !important; min-width: 0 !important; height: 34px !important; min-height: 34px !important; margin: 0 !important; padding: 4px 10px !important; font-size: 14px !important; border-radius: 8px !important; }',
      'body #ajax_dt thead tr:nth-child(2), body .dataTables_scrollHead thead tr:nth-child(2) { display: none !important; }',
      'body .dataTables_wrapper { margin-bottom: 0 !important; padding-bottom: 0 !important; min-height: 0 !important; }',
      'body .dataTables_info { margin-top: 6px !important; margin-bottom: 4px !important; font-size: 12px !important; text-align: center !important; }',
      'body .dataTables_paginate { margin-top: 2px !important; margin-bottom: 0 !important; padding-bottom: 0 !important; text-align: center !important; }'
    ].join('\n');
    document.head.appendChild(st);
  }

  // 1. Сжимаем обёртки вокруг раздела программ и скрываем пустые блоки сверху/снизу
  var anchorEl = filterForm || ajaxDt;
  if (anchorEl) {
    var sec = anchorEl.closest('section') || anchorEl.parentElement;
    while (sec && !isRootOrUnsafe(sec) && !sec.querySelector('header, nav, footer, .nd-footer-root')) {
      sec.classList.add('nd-prog-section');
      sec.style.setProperty('padding-top', '4px', 'important');
      sec.style.setProperty('padding-bottom', '4px', 'important');
      sec.style.setProperty('margin-top', '0px', 'important');
      sec.style.setProperty('margin-bottom', '0px', 'important');
      sec.style.setProperty('min-height', '0px', 'important');
      sec.style.setProperty('height', 'auto', 'important');

      var prev = sec.previousElementSibling;
      while (prev) {
        var nextPrev = prev.previousElementSibling;
        if (!prev.querySelector('header, nav, .nd-header-root, a, button, input') && (prev.innerText || '').trim() === '') {
          prev.style.setProperty('display', 'none', 'important');
          prev.style.setProperty('height', '0px', 'important');
        }
        prev = nextPrev;
      }

      var nxt = sec.nextElementSibling;
      while (nxt) {
        var nextNxt = nxt.nextElementSibling;
        if (!nxt.querySelector('footer, .nd-footer-root, a, button, input, table') && (nxt.innerText || '').trim() === '') {
          nxt.style.setProperty('display', 'none', 'important');
          nxt.style.setProperty('height', '0px', 'important');
        }
        nxt = nextNxt;
      }
      sec = sec.parentElement;
    }
  }

  // 2. Убираем пустой зазор между шапкой и хлебными крошками + между пагинацией и подвалом по координатам
  var hdrEl = document.querySelector('.nd-header-root') || document.querySelector('header');
  var crumbsEl = document.querySelector('.breadcrumbs');
  if (hdrEl && crumbsEl) {
    var hb = hdrEl.getBoundingClientRect().bottom;
    var ct = crumbsEl.getBoundingClientRect().top;
    if (ct - hb > 24) {
      document.querySelectorAll('div, section').forEach(function(el) {
        if (el === hdrEl || hdrEl.contains(el) || el.contains(hdrEl)) return;
        if (el === crumbsEl || crumbsEl.contains(el) || el.contains(crumbsEl)) return;
        var r = el.getBoundingClientRect();
        if (r.height > 15 && r.top >= hb - 5 && r.bottom <= ct + 5 && (el.innerText || '').trim() === '') {
          el.style.setProperty('display', 'none', 'important');
        }
      });
    }
  }

  var pagEl = document.querySelector('.dataTables_paginate') || document.querySelector('.dataTables_wrapper');
  var ftrEl = document.querySelector('.nd-footer-root') || document.querySelector('footer');
  if (pagEl && ftrEl) {
    var pb = pagEl.getBoundingClientRect().bottom;
    var ft = ftrEl.getBoundingClientRect().top;
    if (ft - pb > 24) {
      document.querySelectorAll('div, section').forEach(function(el) {
        if (el === pagEl || pagEl.contains(el) || el.contains(pagEl)) return;
        if (el === ftrEl || ftrEl.contains(el) || el.contains(ftrEl)) return;
        var r = el.getBoundingClientRect();
        if (r.height > 15 && r.top >= pb - 5 && r.bottom <= ft + 5 && (el.innerText || '').trim() === '') {
          el.style.setProperty('display', 'none', 'important');
        }
      });
    }
  }

  if (filterForm) {
    Array.from(filterForm.children).forEach(function(ch) {
      if (!ch.classList.contains('btn-group') && ch.querySelector('button, input[type="submit"]')) {
        ch.classList.add('nd-prog-submit-wrap');
      }
    });
    var orderBox = filterForm.closest('.filters-order');
    if (orderBox) {
      var selGroups = Array.from(filterForm.querySelectorAll('.btn-group')).filter(function(g) { return !g.classList.contains('date-range'); });
      selGroups.forEach(function(g, idx) {
        g.classList.remove('nd-order-btns-row', 'nd-prog-submit-wrap', 'nd-filter-btns-3');
        g.style.removeProperty('grid-template-columns');
        g.style.removeProperty('gap');
        g.style.setProperty('display', 'block', 'important');
        g.style.setProperty('width', '100%', 'important');
        g.style.setProperty('max-width', '100%', 'important');
        g.style.setProperty('min-width', '0px', 'important');
        g.style.setProperty('float', 'none', 'important');
        g.style.setProperty('margin', '0px', 'important');
        var bs = g.querySelector('.bootstrap-select');
        if (bs) {
          bs.style.setProperty('display', 'block', 'important');
          bs.style.setProperty('width', '100%', 'important');
          bs.style.setProperty('max-width', '100%', 'important');
          bs.style.setProperty('min-width', '0px', 'important');
        }
        if (selGroups.length % 2 === 1 && idx === selGroups.length - 1) {
          g.classList.add('nd-order-last-select');
          g.style.setProperty('grid-column', '1 / -1', 'important');
        } else {
          g.classList.remove('nd-order-last-select');
          g.style.removeProperty('grid-column');
        }
      });
      var btnBox = filterForm.querySelector('.but');
      if (btnBox) {
        btnBox.classList.remove('nd-filter-btns-3', 'nd-prog-submit-wrap');
        btnBox.classList.add('nd-order-btns-row');
        btnBox.style.setProperty('grid-column', '1 / -1', 'important');
        btnBox.style.setProperty('display', 'grid', 'important');
        btnBox.style.setProperty('grid-template-columns', 'repeat(2, minmax(0, 1fr))', 'important');
        btnBox.style.setProperty('gap', '6px', 'important');
        btnBox.style.setProperty('width', '100%', 'important');
        btnBox.style.setProperty('margin', '4px 0 0 0', 'important');
        btnBox.style.setProperty('padding', '0', 'important');
      }
      if (!window.__ndOrderDateFixV7) {
        window.__ndOrderDateFixV7 = true;
        window.__ndActiveDateInput = null;
        var trackInp = function(ev) {
          var t = ev.target;
          if (t && (t.id === 'date_from_filter' || t.id === 'date_to_filter')) {
            window.__ndActiveDateInput = t;
          }
        };
        window.addEventListener('focusin', trackInp, true);
        window.addEventListener('pointerdown', trackInp, true);
        window.addEventListener('mousedown', trackInp, true);
        window.addEventListener('touchstart', trackInp, true);
        var handlePick = function(ev) {
          if (!document.querySelector('.filters-order')) return;
          var x = (ev.touches && ev.touches[0]) ? ev.touches[0].clientX : ((ev.changedTouches && ev.changedTouches[0]) ? ev.changedTouches[0].clientX : ev.clientX);
          var y = (ev.touches && ev.touches[0]) ? ev.touches[0].clientY : ((ev.changedTouches && ev.changedTouches[0]) ? ev.changedTouches[0].clientY : ev.clientY);
          var td = (ev.target && ev.target.closest) ? ev.target.closest('.datepicker td.day:not(.disabled)') : null;
          if (!td && typeof x === 'number' && typeof y === 'number') {
            var allDays = Array.from(document.querySelectorAll('.datepicker td.day:not(.disabled)'));
            for (var i = 0; i < allDays.length; i++) {
              var r = allDays[i].getBoundingClientRect();
              if (r.width > 0 && x >= r.left && x <= r.right && y >= r.top && y <= r.bottom) {
                td = allDays[i];
                break;
              }
            }
          }
          if (!td) return;
          var inp = window.__ndActiveDateInput || document.getElementById('date_to_filter');
          if (!inp) return;
          var ts = parseInt(td.getAttribute('data-date'), 10);
          if (!isNaN(ts)) {
            ev.preventDefault();
            ev.stopImmediatePropagation();
            var d = new Date(ts);
            var localDate = new Date(d.getUTCFullYear(), d.getUTCMonth(), d.getUTCDate());
            var dd = ('0' + d.getUTCDate()).slice(-2);
            var mm = ('0' + (d.getUTCMonth() + 1)).slice(-2);
            var val = dd + '.' + mm + '.' + d.getUTCFullYear();
            try {
              if (window.$ && window.$(inp).datepicker) {
                window.$(inp).datepicker('setDate', localDate);
                window.$(inp).datepicker('hide');
              } else {
                inp.value = val;
              }
            } catch (e) {
              inp.value = val;
            }
            if (!inp.value) inp.value = val;
            inp.dispatchEvent(new Event('change', { bubbles: true }));
          }
        };
        window.addEventListener('pointerdown', handlePick, true);
        window.addEventListener('touchstart', handlePick, { capture: true, passive: false });
        window.addEventListener('mousedown', handlePick, true);
        window.addEventListener('click', handlePick, true);
      }
      var oStId = 'nd-order-filters-v3';
      if (!document.getElementById(oStId)) {
        var ost = document.createElement('style');
        ost.id = oStId;
        ost.textContent = [
          'body .datepicker, body .datepicker-dropdown { z-index: 99999 !important; max-width: calc(100vw - 24px) !important; box-sizing: border-box !important; }',
          'body .datepicker::before, body .datepicker::after, body .datepicker-dropdown::before, body .datepicker-dropdown::after { pointer-events: none !important; }',
          'body .datepicker table { display: table !important; width: 100% !important; min-width: 0 !important; }',
          'body .datepicker tr { display: table-row !important; }',
          'body .datepicker th, body .datepicker td { display: table-cell !important; position: relative !important; z-index: 2 !important; }',
          'body .nd-hidden-block, body .nd-hidden-dirs { display: none !important; height: 0 !important; min-height: 0 !important; margin: 0 !important; padding: 0 !important; overflow: hidden !important; }',
          'body .breadcrumbs { margin-top: 2px !important; padding-top: 0 !important; }',
          'body section.programs > .container-max-width, body .programs .container-max-width { padding-top: 6px !important; margin-top: 0 !important; }',
          'body .filters-order { padding: 8px 10px !important; margin: 0 0 10px 0 !important; width: 100% !important; max-width: 100% !important; box-sizing: border-box !important; }',
          'body .filters-order h3 { font-size: 14px !important; font-weight: 700 !important; margin: 0 0 8px 0 !important; }',
          'body .filters-order ~ .dataTables_wrapper .dataTables_length, body .filters-order ~ .dataTables_wrapper .dataTables_filter, body .dataTables_wrapper .dataTables_length, body .dataTables_wrapper .dataTables_filter { padding-left: 4px !important; padding-right: 4px !important; box-sizing: border-box !important; }',
          'body .filters-order #page_filter_form { display: grid !important; grid-template-columns: 1fr 1fr !important; gap: 8px !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; box-sizing: border-box !important; }',
          'body .filters-order #page_filter_form .btn-group.date-range { grid-column: 1 / -1 !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; padding: 0 !important; float: none !important; }',
          'body .filters-order #page_filter_form .btn-group.date-range .input-group.date { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; gap: 6px !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; box-sizing: border-box !important; }',
          'body .filters-order #page_filter_form .btn-group.date-range .input-group-addon { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; min-width: 0 !important; height: 36px !important; padding: 0 4px !important; margin: 0 !important; font-size: 12.5px !important; font-weight: 500 !important; background: transparent !important; border: none !important; flex: 0 0 auto !important; }',
          'body .filters-order #page_filter_form .btn-group.date-range input.form-control { display: block !important; flex: 1 1 0 !important; width: 0 !important; min-width: 0 !important; max-width: 100% !important; height: 36px !important; min-height: 36px !important; max-height: 36px !important; padding: 4px 8px !important; margin: 0 !important; font-size: 12.5px !important; text-align: center !important; border-radius: 8px !important; box-sizing: border-box !important; }',
          'html body .filters-order form#page_filter_form .btn-group:not(.date-range), html body .filters-order form#page_filter_form .btn-group:not(.date-range)[style] { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; float: none !important; margin: 0 !important; }',
          'html body .filters-order form#page_filter_form .btn-group.nd-order-last-select, html body .filters-order form#page_filter_form .btn-group.nd-order-last-select[style] { grid-column: 1 / -1 !important; }',
          'body .filters-order .bootstrap-select { position: relative !important; }',
          'body > .bs-container.bootstrap-select { left: 12px !important; right: 12px !important; width: calc(100vw - 24px) !important; max-width: calc(100vw - 24px) !important; z-index: 99990 !important; box-sizing: border-box !important; }',
          'body > .bs-container.bootstrap-select .dropdown-menu, body > .bs-container.bootstrap-select .dropdown-menu.open { position: relative !important; top: 0 !important; left: 0 !important; right: 0 !important; width: 100% !important; min-width: 100% !important; max-width: 100% !important; max-height: 240px !important; margin: 2px 0 0 0 !important; padding: 4px 0 !important; box-sizing: border-box !important; }',
          'body > .bs-container.bootstrap-select .bs-searchbox { padding: 4px 8px !important; }',
          'body > .bs-container.bootstrap-select .bs-searchbox input.form-control { height: 32px !important; min-height: 32px !important; padding: 4px 8px !important; font-size: 12px !important; border-radius: 6px !important; }',
          'body > .bs-container.bootstrap-select .dropdown-menu .inner { max-height: 185px !important; overflow-y: auto !important; }',
          'body > .bs-container.bootstrap-select .dropdown-menu ul.dropdown-menu li a, body > .bs-container.bootstrap-select .dropdown-menu ul.dropdown-menu li a span.text { white-space: normal !important; word-break: break-word !important; line-height: 1.25 !important; font-size: 12px !important; }',
          'body > .bs-container.bootstrap-select .dropdown-menu ul.dropdown-menu li a { padding: 6px 10px !important; }',
          'body .filters-order .bootstrap-select .dropdown-menu.open, body .filters-order .bootstrap-select.open > .dropdown-menu { position: absolute !important; top: 100% !important; left: 0 !important; right: auto !important; width: 220px !important; min-width: 100% !important; max-width: calc(100vw - 28px) !important; max-height: 230px !important; margin-top: 2px !important; padding: 4px 0 !important; box-sizing: border-box !important; z-index: 99990 !important; }',
          'body .filters-order .btn-group:nth-of-type(odd) .bootstrap-select .dropdown-menu.open, body .filters-order .btn-group:nth-of-type(odd) .bootstrap-select.open > .dropdown-menu { left: auto !important; right: 0 !important; }',
          'body .filters-order .btn-group.nd-order-last-select .bootstrap-select .dropdown-menu.open, body .filters-order .btn-group.nd-order-last-select .bootstrap-select.open > .dropdown-menu { left: 0 !important; right: 0 !important; width: 100% !important; }',
          'body .filters-order .bootstrap-select .bs-searchbox { padding: 4px 8px !important; }',
          'body .filters-order .bootstrap-select .bs-searchbox input.form-control { height: 32px !important; min-height: 32px !important; padding: 4px 8px !important; font-size: 12px !important; border-radius: 6px !important; }',
          'body .filters-order .bootstrap-select .dropdown-menu .inner { max-height: 180px !important; overflow-y: auto !important; }',
          'body .filters-order .bootstrap-select .dropdown-menu ul.dropdown-menu li a, body .filters-order .bootstrap-select .dropdown-menu ul.dropdown-menu li a span.text { white-space: normal !important; word-break: break-word !important; line-height: 1.25 !important; font-size: 12px !important; }',
          'body .filters-order .bootstrap-select .dropdown-menu ul.dropdown-menu li a { padding: 6px 10px !important; }',
          'html body .filters-order form#page_filter_form > div.but, html body .filters-order form#page_filter_form > div.but[style], html body .filters-order #page_filter_form .nd-order-btns-row { grid-column: 1 / -1 !important; display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; gap: 6px !important; width: 100% !important; max-width: 100% !important; margin: 4px 0 0 0 !important; padding: 0 !important; }',
          'body .filters-order #page_filter_form .nd-prog-submit-wrap > button, body .filters-order #page_filter_form .nd-prog-submit-wrap > input, body .filters-order #page_filter_form .nd-prog-submit-wrap > a, body .filters-order #page_filter_form .nd-order-btns-row > button, body .filters-order #page_filter_form .nd-order-btns-row > input, body .filters-order #page_filter_form .nd-order-btns-row > a { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 36px !important; min-height: 36px !important; padding: 0 5px !important; margin: 0 !important; font-size: 11px !important; font-weight: 500 !important; line-height: 1.15 !important; white-space: nowrap !important; border-radius: 8px !important; box-sizing: border-box !important; }'
        ].join("\n");
        document.head.appendChild(ost);
      }
    }
    Array.from(new Array()).forEach(function() {
    });
  }

  document.querySelectorAll('#ajax_dt thead tr, .dataTables_scrollHead thead tr, table.datatable thead tr').forEach(function(tr) {
    if (tr.querySelector('input, select')) {
      tr.style.setProperty('display', 'none', 'important');
    }
  });
}


adaptNavigatorLayout();
adaptOrgProfilePage();
adaptProgramsListPage();


if (!window._ndObserverAttached) {
window._ndObserverAttached = true;
var timer = null;
var observer = new MutationObserver(function(muts) { if (muts && muts.length && muts.every(function(m){ var t = m.target; return t && t.closest && (t.id === 'nd-lk-modal-backdrop' || t.closest('#nd-lk-modal-backdrop')); })) return;
clearTimeout(timer);
    adaptProgramsListPage();
timer = setTimeout(function() { adaptNavigatorLayout(); adaptOrgProfilePage(); adaptProgramsListPage(); }, 250);
});
observer.observe(document.body, { childList: true, subtree: true });
}
})();
// === ЗАДАЧА 1: Темы занятий (/journal/topics/list/...) ===
function adaptJournalTopicsPage() {
  if (!/\/journal\/topics\/list\//i.test(window.location.pathname)) return;

  var styleId = 'nd-journal-topics-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      '.nd-topics-group-title {' +
        'display: block !important;' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'white-space: nowrap !important;' +
        'overflow: hidden !important;' +
        'text-overflow: ellipsis !important;' +
        'line-height: 1.25 !important;' +
        'margin: 4px 0 8px 0 !important;' +
        'padding: 4px 22px 4px 0 !important;' +
        'position: relative !important;' +
        'cursor: pointer !important;' +
        'pointer-events: auto !important;' +
        'user-select: none !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-topics-group-title.is-truncated::after {' +
        'content: "ⓘ" !important;' +
        'position: absolute !important;' +
        'right: 2px !important;' +
        'top: 50% !important;' +
        'transform: translateY(-50%) !important;' +
        'font-size: 14px !important;' +
        'color: #2563eb !important;' +
        'font-weight: 700 !important;' +
      '}' +
      '.nd-topics-group-title * {' +
        'font-size: inherit !important;' +
        'white-space: nowrap !important;' +
        'pointer-events: none !important;' +
      '}' +
      '#nd-group-modal-backdrop {' +
        'position: fixed !important;' +
        'top: 0 !important; left: 0 !important; right: 0 !important; bottom: 0 !important;' +
        'background: rgba(15, 23, 42, 0.55) !important;' +
        'z-index: 2147483647 !important;' +
        'display: flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'padding: 16px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '#nd-group-modal-card {' +
        'width: 100% !important;' +
        'max-width: 328px !important;' +
        'max-height: 75vh !important;' +
        'overflow-y: auto !important;' +
        'overflow-x: hidden !important;' +
        'background: #ffffff !important;' +
        'border-radius: 12px !important;' +
        'padding: 16px !important;' +
        'box-shadow: 0 12px 30px rgba(0, 0, 0, 0.25) !important;' +
        'box-sizing: border-box !important;' +
        'text-align: left !important;' +
      '}' +
      '#nd-group-modal-label {' +
        'font-size: 12px !important;' +
        'font-weight: 600 !important;' +
        'color: #64748b !important;' +
        'margin-bottom: 6px !important;' +
      '}' +
      '#nd-group-modal-text {' +
        'font-size: 14px !important;' +
        'line-height: 1.4 !important;' +
        'color: #0f172a !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'margin-bottom: 14px !important;' +
      '}' +
      '#nd-group-modal-close {' +
        'width: 100% !important;' +
        'height: 36px !important;' +
        'border: none !important;' +
        'border-radius: 8px !important;' +
        'background: #2563eb !important;' +
        'color: #ffffff !important;' +
        'font-size: 13px !important;' +
        'font-weight: 600 !important;' +
        'cursor: pointer !important;' +
      '}' +
      '.nd-topics-btn-row {' +
        'display: grid !important;' +
        'grid-template-columns: 0.85fr 1.3fr !important;' +
        'gap: 8px !important;' +
        'margin: 8px 0 10px 0 !important;' +
        'width: 100% !important;' +
      '}' +
      '.nd-topics-btn-row > a.green-button,' +
      '.nd-topics-btn-row > a.blue-button {' +
        'display: inline-flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'width: 100% !important;' +
        'min-width: 0 !important;' +
        'height: 36px !important;' +
        'min-height: 36px !important;' +
        'padding: 4px 10px !important;' +
        'margin: 0 !important;' +
        'font-size: 11.5px !important;' +
        'line-height: 1.15 !important;' +
        'white-space: nowrap !important;' +
        'border-radius: 8px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-topics-btn-row > a.blue-button svg,' +
      '.nd-topics-btn-row > a.blue-button i,' +
      '.nd-topics-btn-row > a.blue-button img {' +
        'margin-right: 5px !important;' +
        'flex-shrink: 0 !important;' +
      '}' +
      '.nd-topics-table-wrap {' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'overflow-x: auto !important;' +
        '-webkit-overflow-scrolling: touch !important;' +
        'padding: 0 !important;' +
      '}' +
      '.nd-topics-table-wrap > table {' +
        'width: max-content !important;' +
        'min-width: 100% !important;' +
        'margin-bottom: 8px !important;' +
      '}' +
      '.nd-topics-table-wrap > table th:nth-child(1),' +
      '.nd-topics-table-wrap > table td:nth-child(1) {' +
        'width: 38px !important;' +
        'min-width: 38px !important;' +
        'max-width: 38px !important;' +
        'padding: 6px 3px !important;' +
        'text-align: center !important;' +
        'font-size: 11px !important;' +
        'white-space: nowrap !important;' +
      '}' +
      '.nd-topics-table-wrap > table th:nth-child(2),' +
      '.nd-topics-table-wrap > table td:nth-child(2) {' +
        'width: calc(100vw - 68px) !important;' +
        'min-width: calc(100vw - 68px) !important;' +
        'max-width: calc(100vw - 68px) !important;' +
        'padding: 8px 8px !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'line-height: 1.28 !important;' +
        'font-size: 12px !important;' +
        'vertical-align: middle !important;' +
      '}' +
      '.nd-topics-table-wrap > table th:nth-child(n+3),' +
      '.nd-topics-table-wrap > table td:nth-child(n+3) {' +
        'white-space: nowrap !important;' +
        'padding: 6px 8px !important;' +
        'font-size: 12px !important;' +
        'vertical-align: middle !important;' +
      '}';
    document.head.appendChild(st);
  }

  function showGroupFullModal(fullText) {
    var old = document.getElementById('nd-group-modal-backdrop');
    if (old) old.remove();
    var backdrop = document.createElement('div');
    backdrop.id = 'nd-group-modal-backdrop';
    var card = document.createElement('div');
    card.id = 'nd-group-modal-card';
    var lbl = document.createElement('div');
    lbl.id = 'nd-group-modal-label';
    lbl.textContent = 'Полное наименование группы';
    var txt = document.createElement('div');
    txt.id = 'nd-group-modal-text';
    txt.textContent = fullText.replace(/^\s*Группа\s*:\s*/i, '').trim();
    var btn = document.createElement('button');
    btn.id = 'nd-group-modal-close';
    btn.type = 'button';
    btn.textContent = 'Закрыть';
    backdrop.appendChild(card);
    card.appendChild(lbl);
    card.appendChild(txt);
    card.appendChild(btn);
    document.body.appendChild(backdrop);
  }

  if (!window.__ndTopicsModalCaptureBound) {
    window.__ndTopicsModalCaptureBound = true;
    var lastOpenTs = 0;
    var onDocCapture = function(e) {
      var closeBtn = e.target && e.target.closest ? e.target.closest('#nd-group-modal-close') : null;
      var backdrop = document.getElementById('nd-group-modal-backdrop');
      if (closeBtn || (backdrop && e.target === backdrop)) {
        e.preventDefault();
        e.stopPropagation();
        if (backdrop) backdrop.remove();
        return;
      }
      var titleEl = e.target && e.target.closest ? e.target.closest('.nd-topics-group-title') : null;
      if (titleEl) {
        e.preventDefault();
        e.stopPropagation();
        var now = Date.now();
        if (now - lastOpenTs < 300) return;
        lastOpenTs = now;
        showGroupFullModal((titleEl.textContent || '').trim());
      }
    };
    document.addEventListener('pointerdown', onDocCapture, true);
    document.addEventListener('click', onDocCapture, true);
  }

  var grpEl = Array.prototype.slice.call(document.querySelectorAll('h1, h2, h3, h4, h5, p')).find(function(el) {
    var t = (el.textContent || '').trim();
    return el.offsetParent !== null && /^Группа\s*:/i.test(t) && t.length < 400;
  });
  if (grpEl) {
    grpEl.classList.add('nd-topics-group-title');
    var maxW = (grpEl.parentElement ? grpEl.parentElement.clientWidth : 0) || (window.innerWidth - 32);
    var fs = 13.5;
    grpEl.style.setProperty('font-size', fs + 'px', 'important');
    while (grpEl.scrollWidth > maxW && fs > 11) {
      fs -= 0.5;
      grpEl.style.setProperty('font-size', fs + 'px', 'important');
    }
    if (grpEl.scrollWidth > grpEl.clientWidth) {
      grpEl.classList.add('is-truncated');
    } else {
      grpEl.classList.remove('is-truncated');
    }
  }

  var addBtn = document.querySelector('a.green-button');
  var expBtn = document.querySelector('a.blue-button');
  if (addBtn && expBtn && addBtn.parentElement === expBtn.parentElement) {
addBtn.parentElement.classList.add('nd-topics-btn-row');
}
var tbl = document.querySelector('.programs-container table.table');
if (tbl && tbl.parentElement) {
tbl.parentElement.classList.add('nd-topics-table-wrap');
}
}
// === ЗАДАЧА 2: Страница Занятие (/journal/schedule/item/...) ===
function adaptJournalScheduleTablePage() {
  if (!/\/journal\/schedule\/item\//i.test(window.location.pathname)) return;

  var styleId = 'nd-journal-schedule-item-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      'div.bootstrap-select.nd-edutopic-bs,' +
      'div.bootstrap-select.nd-edutopic-bs > button.dropdown-toggle,' +
      'button[data-id="EDUTOPICFK"] {' +
        'height: auto !important;' +
        'max-height: none !important;' +
        'min-height: 38px !important;' +
      '}' +
      'div.bootstrap-select.nd-edutopic-bs > button.dropdown-toggle,' +
      'button[data-id="EDUTOPICFK"] {' +
        'display: flex !important;' +
        'align-items: center !important;' +
        'padding: 7px 28px 7px 12px !important;' +
        'white-space: normal !important;' +
      '}' +
      'button[data-id="EDUTOPICFK"] .filter-option,' +
      'button[data-id="EDUTOPICFK"] .filter-option-inner,' +
      'button[data-id="EDUTOPICFK"] .filter-option-inner-inner,' +
      '.nd-edutopic-bs .filter-option,' +
      '.nd-edutopic-bs .filter-option-inner,' +
      '.nd-edutopic-bs .filter-option-inner-inner {' +
        'position: static !important;' +
        'display: block !important;' +
        'width: 100% !important;' +
        'height: auto !important;' +
        'max-height: none !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'line-height: 1.32 !important;' +
        'overflow: visible !important;' +
        'text-overflow: clip !important;' +
        'float: none !important;' +
      '}' +
      'body > .bs-container.bootstrap-select .dropdown-menu li a,' +
      'body > .bs-container.bootstrap-select .dropdown-menu li a span.text,' +
      '.nd-edutopic-bs .dropdown-menu li a,' +
      '.nd-edutopic-bs .dropdown-menu li a span.text {' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'line-height: 1.28 !important;' +
      '}' +
      '.nd-sched-students-wrap {' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'overflow-x: hidden !important;' +
        'padding-left: 0 !important;' +
        'padding-right: 0 !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-sched-students-table {' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'table-layout: fixed !important;' +
        'margin-bottom: 10px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-sched-students-table th,' +
      '.nd-sched-students-table td {' +
        'padding: 6px 3px !important;' +
        'font-size: 11.5px !important;' +
        'line-height: 1.25 !important;' +
        'vertical-align: middle !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-sched-students-table th:nth-child(1),' +
      '.nd-sched-students-table td:nth-child(1) {' +
        'width: 24px !important;' +
        'text-align: center !important;' +
        'padding-left: 1px !important;' +
        'padding-right: 1px !important;' +
        'white-space: nowrap !important;' +
      '}' +
      '.nd-sched-students-table th:nth-child(2),' +
      '.nd-sched-students-table td:nth-child(2) {' +
        'width: auto !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'text-align: left !important;' +
      '}' +
      '.nd-sched-students-table th:nth-child(3),' +
      '.nd-sched-students-table td:nth-child(3) {' +
        'width: 66px !important;' +
        'text-align: center !important;' +
      '}' +
      '.nd-sched-students-table th:nth-child(4),' +
      '.nd-sched-students-table td:nth-child(4) {' +
        'width: 84px !important;' +
        'text-align: left !important;' +
      '}' +
      '.nd-sched-students-table td:nth-child(3) select,' +
      '.nd-sched-students-table td:nth-child(4) input,' +
      '.nd-sched-students-table td:nth-child(4) textarea {' +
        'width: 100% !important;' +
        'min-width: 0 !important;' +
        'max-width: 100% !important;' +
        'height: 30px !important;' +
        'min-height: 30px !important;' +
        'padding: 2px 4px !important;' +
        'font-size: 11px !important;' +
        'box-sizing: border-box !important;' +
      '}';
    document.head.appendChild(st);
  }

  var eduSel = document.getElementById('EDUTOPICFK');
  if (eduSel) {
    var bsWrap = eduSel.closest('.bootstrap-select');
    if (bsWrap) {
      bsWrap.classList.add('nd-edutopic-bs');
      bsWrap.style.setProperty('height', 'auto', 'important');
      bsWrap.style.setProperty('max-height', 'none', 'important');
      var btn = bsWrap.querySelector('button.dropdown-toggle');
      if (btn) {
        btn.style.setProperty('height', 'auto', 'important');
        btn.style.setProperty('max-height', 'none', 'important');
        btn.style.setProperty('white-space', 'normal', 'important');
      }
    }
  }

  var tables = document.querySelectorAll('table.table');
  for (var i = 0; i < tables.length; i++) {
    var ths = tables[i].querySelectorAll('th');
    if (ths.length >= 4 && /Обучающийся/i.test(ths[1].textContent || '')) {
      tables[i].classList.add('nd-sched-students-table');
      if (tables[i].parentElement) {
        tables[i].parentElement.classList.add('nd-sched-students-wrap');
      }
      if (/№\s*п\/п/i.test(ths[0].textContent || '')) {
        ths[0].textContent = '№';
      }
    }
  }
}

// === ЗАДАЧА 3.2: Страница Список организаций (/org/tch_list) ===
function adaptOrgsListPage() {
  var p = window.location.pathname.toLowerCase();
  var tbl = document.getElementById('datatable');
  var isOrgsPage = p.indexOf('/org/tch_list') === 0 || (p.indexOf('/org/') === 0 && tbl && (tbl.textContent || '').indexOf('Код ОО') !== -1);
  if (!isOrgsPage) {
    document.body.classList.remove('nd-orgs-list-page');
    return;
  }
  document.body.classList.add('nd-orgs-list-page');

  if (!document.getElementById('nd-orgs-list-fix')) {
    var st = document.createElement('style');
    st.id = 'nd-orgs-list-fix';
    st.textContent =
      'html, body.nd-orgs-list-page { min-height: 100vh !important; background-color: #e6edf7 !important; }' +
      'body.nd-orgs-list-page { display: flex !important; flex-direction: column !important; }' +
      'body.nd-orgs-list-page main, body.nd-orgs-list-page .nd-ol-unclip { width: 100% !important; max-width: 100% !important; min-width: 0 !important; background-color: #e6edf7 !important; margin: 0 !important; padding-left: 0 !important; padding-right: 0 !important; padding-bottom: 0 !important; flex: 1 0 auto !important; overflow: visible !important; overflow-x: visible !important; box-sizing: border-box !important; }' +
      'body.nd-orgs-list-page .breadcrumbs, body.nd-orgs-list-page .dataTables_length, body.nd-orgs-list-page .dataTables_filter { padding-left: 12px !important; padding-right: 12px !important; }' +
      'body.nd-orgs-list-page #datatable_wrapper, body.nd-orgs-list-page .dataTables_wrapper { width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; padding: 0 !important; overflow: visible !important; overflow-x: visible !important; background: transparent !important; box-sizing: border-box !important; }' +
      'body.nd-orgs-list-page .nd-ol-scroll, body.nd-orgs-list-page .table-responsive, body.nd-orgs-list-page .dataTables_scrollBody { display: block !important; width: calc(100% - 8px) !important; max-width: calc(100% - 8px) !important; min-width: 0 !important; margin: 0 auto !important; padding: 0 0 4px 0 !important; overflow-x: scroll !important; overflow-y: visible !important; -webkit-overflow-scrolling: touch !important; touch-action: pan-x pan-y !important; scrollbar-width: thin !important; border-top: 1px solid #e2e8f0 !important; border-bottom: 1px solid #e2e8f0 !important; background: #fff !important; box-sizing: border-box !important; }' +
      'body.nd-orgs-list-page .nd-ol-scroll::-webkit-scrollbar { height: 6px !important; display: block !important; }' +
      'body.nd-orgs-list-page .nd-ol-scroll::-webkit-scrollbar-thumb { background: #94a3b8 !important; border-radius: 3px !important; }' +
      'html body.nd-orgs-list-page #datatable, html body.nd-orgs-list-page table.dataTable { width: max-content !important; min-width: 100% !important; max-width: none !important; table-layout: auto !important; margin: 0 !important; border-collapse: collapse !important; }' +
      'html body.nd-orgs-list-page #datatable th:nth-child(-n+9), html body.nd-orgs-list-page #datatable td:nth-child(-n+9) { display: table-cell !important; width: auto !important; min-width: 86px !important; max-width: 240px !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; padding: 8px 8px !important; font-size: 12px !important; text-align: left !important; vertical-align: middle !important; }' +
      'html body.nd-orgs-list-page #datatable th:nth-child(n+10), html body.nd-orgs-list-page #datatable td:nth-child(n+10) { display: none !important; }' +
      'html body.nd-orgs-list-page #datatable th:nth-child(2), html body.nd-orgs-list-page #datatable td:nth-child(2) { min-width: 72px !important; text-align: center !important; white-space: nowrap !important; }' +
      'html body.nd-orgs-list-page #datatable th:nth-child(3), html body.nd-orgs-list-page #datatable td:nth-child(3), html body.nd-orgs-list-page #datatable th:nth-child(4), html body.nd-orgs-list-page #datatable td:nth-child(4) { min-width: 185px !important; max-width: 260px !important; }' +
      'html body.nd-orgs-list-page #datatable th:nth-child(9), html body.nd-orgs-list-page #datatable td:nth-child(9) { min-width: 96px !important; max-width: none !important; text-align: center !important; white-space: nowrap !important; padding-right: 14px !important; }' +
      'body.nd-orgs-list-page .dataTables_info { display: block !important; margin-top: 10px !important; padding-top: 4px !important; clear: both !important; text-align: center !important; font-size: 12px !important; }' +
      'body.nd-orgs-list-page footer, body.nd-orgs-list-page .footer, body.nd-orgs-list-page .nd-footer-root { margin-top: auto !important; }';
    document.head.appendChild(st);
  }

  if (tbl) {
    if (!tbl.parentElement.classList.contains('nd-ol-scroll') && !tbl.closest('.table-responsive, .dataTables_scrollBody')) {
      var olWrap = document.createElement('div');
      olWrap.className = 'nd-ol-scroll';
      tbl.parentNode.insertBefore(olWrap, tbl);
      olWrap.appendChild(tbl);
    }
    var olAnc = (tbl.closest('.nd-ol-scroll, .table-responsive, .dataTables_scrollBody') || tbl).parentElement;
    while (olAnc && olAnc !== document.body && olAnc !== document.documentElement) {
      olAnc.classList.add('nd-ol-unclip');
      olAnc = olAnc.parentElement;
    }
  }
}

// === ЗАДАЧА 3.1: Страница Журналы архивных групп (/journal/archive/) ===
function adaptJournalArchivePage() {
  if (!/^\/journal\/archive\/?$/i.test(window.location.pathname)) {
    document.body.classList.remove('nd-journal-archive-page');
    return;
  }
  document.body.classList.add('nd-journal-archive-page');

  if (!document.getElementById('nd-journal-archive-fix')) {
    var st = document.createElement('style');
    st.id = 'nd-journal-archive-fix';
    st.textContent =
      'html, body.nd-journal-archive-page { min-height: 100vh !important; background-color: #e6edf7 !important; }' +
      'body.nd-journal-archive-page { display: flex !important; flex-direction: column !important; }' +
      'body.nd-journal-archive-page main, body.nd-journal-archive-page .nd-ja-wrap { background-color: #e6edf7 !important; margin-bottom: 0 !important; padding-bottom: 0 !important; flex: 1 0 auto !important; }' +
      'body.nd-journal-archive-page .nd-ja-scroll { display: block !important; width: calc(100vw - 12px) !important; max-width: calc(100vw - 12px) !important; margin-left: calc(50% - 50vw + 6px) !important; margin-right: calc(50% - 50vw + 6px) !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; background: #fff !important; }' +
      'body.nd-journal-archive-page footer, body.nd-journal-archive-page .footer, body.nd-journal-archive-page .nd-footer-root { margin-top: auto !important; }';
    document.head.appendChild(st);
  }

  var mainEl = document.querySelector('main') || document.querySelector('.content-create-page') || document.querySelector('.container');
  if (mainEl && mainEl.parentElement === document.body) {
    mainEl.classList.add('nd-ja-wrap');
  }
  var tbl = document.querySelector('table');
  if (tbl && !tbl.parentElement.classList.contains('nd-ja-scroll')) {
    var w = document.createElement('div');
    w.className = 'nd-ja-scroll';
    tbl.parentNode.insertBefore(w, tbl);
    w.appendChild(tbl);
  }
}

// === ЗАДАЧА 3: Страница Журналы (/journal/) ===
function adaptJournalListPage() {
  if (!/^\/journal\/?$/i.test(window.location.pathname)) {
    document.body.classList.remove('nd-journal-list-page');
    return;
  }
  document.body.classList.add('nd-journal-list-page');

  var styleId = 'nd-journal-list-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      'a.nd-journal-report-btn {' +
        'display: inline-flex !important;' +
        'flex-direction: column !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'width: 100% !important;' +
        'height: auto !important;' +
        'min-height: 44px !important;' +
        'padding: 7px 12px !important;' +
        'margin: 4px 0 8px 0 !important;' +
        'line-height: 1.25 !important;' +
        'font-size: 13px !important;' +
        'text-align: center !important;' +
        'border-radius: 10px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'a.nd-journal-report-btn .nd-jrep-line1 {' +
        'display: inline-flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'gap: 6px !important;' +
        'font-weight: 600 !important;' +
      '}' +
      'a.nd-journal-report-btn .nd-jrep-line1 img {' +
        'width: 14px !important;' +
        'height: 14px !important;' +
        'margin: 0 !important;' +
      '}' +
      'a.nd-journal-report-btn .nd-jrep-line2 {' +
        'display: block !important;' +
        'font-size: 12.5px !important;' +
        'margin-top: 2px !important;' +
      '}' +
      'body #datatable.nd-journal-list-table {' +
        'table-layout: fixed !important;' +
        'width: 610px !important;' +
        'min-width: 610px !important;' +
      '}' +
      'body #datatable.nd-journal-list-table col:nth-child(1),' +
      'body #datatable.nd-journal-list-table thead th:nth-child(1),' +
      'body #datatable.nd-journal-list-table tbody td:nth-child(1) {' +
        'width: 34px !important;' +
        'min-width: 34px !important;' +
        'max-width: 34px !important;' +
        'padding: 6px 2px !important;' +
        'text-align: center !important;' +
        'white-space: nowrap !important;' +
        'overflow: hidden !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body #datatable.nd-journal-list-table thead th:nth-child(1) {' +
        'font-size: 11px !important;' +
        'padding-right: 10px !important;' +
      '}' +
      'body #datatable.nd-journal-list-table col:nth-child(2),' +
      'body #datatable.nd-journal-list-table thead th:nth-child(2),' +
      'body #datatable.nd-journal-list-table tbody td:nth-child(2) {' +
        'width: 190px !important;' +
        'min-width: 190px !important;' +
        'max-width: 190px !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
      '}' +
      'body #datatable.nd-journal-list-table col:nth-child(3),' +
      'body #datatable.nd-journal-list-table thead th:nth-child(3),' +
      'body #datatable.nd-journal-list-table tbody td:nth-child(3) {' +
        'width: 115px !important;' +
        'min-width: 115px !important;' +
        'max-width: 115px !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
      '}' +
      'body #datatable.nd-journal-list-table col:nth-child(4),' +
      'body #datatable.nd-journal-list-table thead th:nth-child(4),' +
      'body #datatable.nd-journal-list-table tbody td:nth-child(4) {' +
        'width: 120px !important;' +
        'min-width: 120px !important;' +
        'max-width: 120px !important;' +
        'white-space: normal !important;' +
      '}' +
      'body #datatable.nd-journal-list-table col:nth-child(5),' +
      'body #datatable.nd-journal-list-table thead th:nth-child(5),' +
      'body #datatable.nd-journal-list-table tbody td:nth-child(5) {' +
        'width: 151px !important;' +
        'min-width: 151px !important;' +
        'max-width: 151px !important;' +
      '}' +
      'body.nd-journal-list-page #datatable_wrapper, body.nd-journal-list-page .dataTables_wrapper, body.nd-journal-list-page .nd-jl-unclip { overflow: visible !important; overflow-x: visible !important; background: transparent !important; }' +
      'body.nd-journal-list-page .nd-jl-scroll, body.nd-journal-list-page .table-responsive, body.nd-journal-list-page .dataTables_scrollBody { display: block !important; width: calc(100vw - 12px) !important; max-width: calc(100vw - 12px) !important; margin-left: calc(50% - 50vw + 6px) !important; margin-right: calc(50% - 50vw + 6px) !important; padding: 0 !important; overflow-x: auto !important; overflow-y: visible !important; -webkit-overflow-scrolling: touch !important; touch-action: pan-x pan-y !important; border-top: 1px solid #e2e8f0 !important; border-bottom: 1px solid #e2e8f0 !important; background: #fff !important; box-sizing: border-box !important; }' +
      'body.nd-journal-list-page #datatable.nd-journal-list-table { width: 610px !important; min-width: 610px !important; max-width: none !important; margin: 0 !important; }' +
      'body.nd-journal-list-page .dataTables_info { display: block !important; margin-top: 10px !important; padding-top: 4px !important; clear: both !important; text-align: center !important; font-size: 12px !important; }' +
      'html, body.nd-journal-list-page { min-height: 100vh !important; background-color: #e6edf7 !important; }' +
      'body.nd-journal-list-page { display: flex !important; flex-direction: column !important; }' +
      'body.nd-journal-list-page main, body.nd-journal-list-page .nd-jl-unclip { background-color: #e6edf7 !important; margin-bottom: 0 !important; padding-bottom: 0 !important; }' +
      'body.nd-journal-list-page footer, body.nd-journal-list-page .footer, body.nd-journal-list-page .nd-footer-root { margin-top: auto !important; }';
    document.head.appendChild(st);
  }

  var repBtn = document.querySelector('a.green-button');
  if (repBtn && /Качество ведения журналов/i.test(repBtn.textContent || '')) {
    repBtn.classList.add('nd-journal-report-btn');
    if (!repBtn.dataset.ndFormatted) {
      var img = repBtn.querySelector('img');
      var imgHtml = img ? img.outerHTML : '';
      repBtn.innerHTML =
        '<span class="nd-jrep-line1">Выгрузить отчёт ' + imgHtml + '</span>' +
        '<span class="nd-jrep-line2">«Качество ведения журналов»</span>';
      repBtn.dataset.ndFormatted = '1';
    }
  }

  var tbl = document.getElementById('datatable');
  if (tbl) {
    tbl.classList.add('nd-journal-list-table');
    if (!tbl.parentElement.classList.contains('nd-jl-scroll') && !tbl.closest('.table-responsive, .dataTables_scrollBody')) {
      var jlWrap = document.createElement('div');
      jlWrap.className = 'nd-jl-scroll';
      tbl.parentNode.insertBefore(jlWrap, tbl);
      jlWrap.appendChild(tbl);
    }
    var jlAnc = (tbl.closest('.nd-jl-scroll, .table-responsive, .dataTables_scrollBody') || tbl).parentElement;
    while (jlAnc && jlAnc !== document.body && jlAnc !== document.documentElement) {
      jlAnc.classList.add('nd-jl-unclip');
      jlAnc = jlAnc.parentElement;
    }

    window.__ndJournalTeachersCache = window.__ndJournalTeachersCache || {};
    tbl.querySelectorAll('tbody tr').forEach(function(tr) {
      var tds = tr.querySelectorAll('td');
      if (tds.length < 5) return;
      var teacherTd = tds[3];
      if ((teacherTd.textContent || '').trim() !== '' || teacherTd.dataset.ndTeachersLoading) return;
      var link = tds[4].querySelector('a[href*="/schedule/"], a[href*="/topics/"], a[href*="/students/"]');
      if (!link) return;
      var m = (link.getAttribute('href') || '').match(/([A-F0-9]{32})/i);
      if (!m) return;
      var guid = m[1];
      teacherTd.dataset.ndTeachersLoading = '1';

      function renderTeachers(list) {
        if (!list || !list.length) return;
        teacherTd.innerHTML = '';
        list.forEach(function(name, idx) {
          var line = document.createElement('div');
          line.style.cssText = 'font-size: 11.5px; line-height: 1.25; margin-bottom: ' + (idx < list.length - 1 ? '4px' : '0') + ';';
          line.textContent = name;
          teacherTd.appendChild(line);
        });
      }

      if (window.__ndJournalTeachersCache[guid]) {
        renderTeachers(window.__ndJournalTeachersCache[guid]);
        return;
      }

      fetch('/programs/subgroups_view/' + guid, { credentials: 'same-origin' })
        .then(function(r) { return r.ok ? r.text() : ''; })
        .then(function(html) {
          if (!html) return;
          var doc = new DOMParser().parseFromString(html, 'text/html');
          var odList = [], mainList = [];
          doc.querySelectorAll('tr').forEach(function(row) {
            var cells = row.querySelectorAll('td, th');
            if (cells.length < 2) return;
            var label = (cells[0].textContent || '').trim();
            if (/^Преподаватели\s*\(ОД\)$/i.test(label)) {
              var links = cells[1].querySelectorAll('a');
              if (links.length) {
                links.forEach(function(a) { var t = (a.textContent || '').trim(); if (t) odList.push(t); });
              } else {
                (cells[1].textContent || '').split(';').forEach(function(s) { var t = s.trim(); if (t) odList.push(t); });
              }
            } else if (/^Преподаватели$/i.test(label)) {
              (cells[1].textContent || '').split(/;|\n/).forEach(function(s) { var t = s.trim(); if (t) mainList.push(t); });
            }
          });
          var result = odList.length ? odList : mainList;
          window.__ndJournalTeachersCache[guid] = result;
          renderTeachers(result);
        })
        .catch(function() {});
    });
    tbl.style.setProperty('table-layout', 'fixed', 'important');
    var firstTh = tbl.querySelector('thead th:nth-child(1)');
    if (firstTh) {
      if (/№\s*п\/п/i.test(firstTh.textContent || '')) {
        firstTh.textContent = '№';
      }
      firstTh.style.setProperty('width', '34px', 'important');
      firstTh.style.setProperty('min-width', '34px', 'important');
      firstTh.style.setProperty('max-width', '34px', 'important');
    }
    var firstCells = tbl.querySelectorAll('tbody td:nth-child(1)');
    for (var i = 0; i < firstCells.length; i++) {
      firstCells[i].style.setProperty('width', '34px', 'important');
      firstCells[i].style.setProperty('min-width', '34px', 'important');
      firstCells[i].style.setProperty('max-width', '34px', 'important');
    }
  }
}

// === ЗАДАЧА 4: Страница Заявки на обучение (/order/index/) ===
function adaptOrdersPageTask4() {
  if (!/\/order\/index/i.test(window.location.pathname) && !document.querySelector('.filters-order')) return;

  var styleId = 'nd-orders-task4-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      '.content-create-page h4.page-header.nd-order-year-header {' +
        'font-size: 22px !important;' +
        'line-height: 1.25 !important;' +
        'padding: 8px 12px !important;' +
        'margin: 6px 0 10px 0 !important;' +
        'border-radius: 10px !important;' +
        'overflow: hidden !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'a.nd-order-add-btn,' +
      'button.nd-order-add-btn {' +
        'display: inline-flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'height: 36px !important;' +
        'min-height: 36px !important;' +
        'padding: 6px 14px !important;' +
        'font-size: 13px !important;' +
        'line-height: 1.2 !important;' +
        'border-radius: 8px !important;' +
        'margin: 2px 0 8px 0 !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body .filters-order .but,' +
      '.content-create-page .filters-order .but {' +
        'display: grid !important;' +
        'grid-template-columns: repeat(2, minmax(0, 1fr)) !important;' +
        'gap: 8px !important;' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'margin-top: 6px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body .filters-order .but > button,' +
      'body .filters-order .but > a {' +
        'width: 100% !important;' +
        'min-width: 0 !important;' +
        'max-width: 100% !important;' +
        'height: 36px !important;' +
        'min-height: 36px !important;' +
        'padding: 4px 8px !important;' +
        'margin: 0 !important;' +
        'font-size: 12.5px !important;' +
        'line-height: 1.15 !important;' +
        'white-space: nowrap !important;' +
        'display: inline-flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'border-radius: 8px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body .filters-order .but > .blue-button {' +
        'grid-row: 1 !important;' +
        'grid-column: 1 / 2 !important;' +
      '}' +
      'body .filters-order .but > .yellow-button {' +
        'grid-row: 1 !important;' +
        'grid-column: 2 / 3 !important;' +
      '}' +
      'body .filters-order .but > .green-button {' +
        'grid-row: 2 !important;' +
        'grid-column: 1 / -1 !important;' +
      '}' +
      '.content-create-page > p.alert.alert-info,' +
      'p.alert.alert-info.nd-order-info-box {' +
        'font-size: 12px !important;' +
        'line-height: 1.3 !important;' +
        'padding: 8px 12px !important;' +
        'margin: 8px 0 !important;' +
        'min-height: 0 !important;' +
        'height: auto !important;' +
        'border-radius: 8px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.content-create-page table.dataTable td:last-child,' +
      '.content-create-page #datatable td:last-child {' +
        'white-space: nowrap !important;' +
        'padding: 6px 6px !important;' +
        'vertical-align: middle !important;' +
      '}' +
      '.content-create-page table.dataTable td:last-child a,' +
      '.content-create-page table.dataTable td:last-child button,' +
      '.content-create-page #datatable td:last-child a,' +
      '.content-create-page #datatable td:last-child button {' +
        'display: inline-flex !important;' +
        'align-items: center !important;' +
        'justify-content: center !important;' +
        'width: 30px !important;' +
        'height: 30px !important;' +
        'min-width: 30px !important;' +
        'min-height: 30px !important;' +
        'max-width: 30px !important;' +
        'max-height: 30px !important;' +
        'padding: 0 !important;' +
        'margin: 0 3px 0 0 !important;' +
        'border-radius: 7px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.content-create-page table.dataTable td:last-child a:last-child,' +
      '.content-create-page table.dataTable td:last-child button:last-child,' +
      '.content-create-page #datatable td:last-child a:last-child,' +
      '.content-create-page #datatable td:last-child button:last-child {' +
        'margin-right: 0 !important;' +
      '}' +
      '.content-create-page table.dataTable td:last-child img,' +
      '.content-create-page table.dataTable td:last-child svg,' +
      '.content-create-page table.dataTable td:last-child i,' +
      '.content-create-page #datatable td:last-child img,' +
      '.content-create-page #datatable td:last-child svg,' +
      '.content-create-page #datatable td:last-child i {' +
        'width: 14px !important;' +
        'height: 14px !important;' +
        'font-size: 13px !important;' +
        'margin: 0 !important;' +
      '}';
    document.head.appendChild(st);
  }

  var yrH4 = document.querySelector('.content-create-page h4.page-header');
  if (yrH4 && /учебный год/i.test(yrH4.textContent || '')) {
    yrH4.classList.add('nd-order-year-header');
    yrH4.style.setProperty('font-size', '22px', 'important');
    yrH4.style.setProperty('border-radius', '10px', 'important');
  }

  var addOrderBtn = Array.prototype.slice.call(document.querySelectorAll('.content-create-page a, .content-create-page button')).find(function(el) {
    return /Добавить заявку/i.test((el.textContent || '').trim());
  });
  if (addOrderBtn) {
    addOrderBtn.classList.add('nd-order-add-btn');
  }

  var butBox = document.querySelector('.filters-order .but');
  if (butBox) {
    butBox.style.setProperty('grid-template-columns', 'repeat(2, minmax(0, 1fr))', 'important');
  }

  var infoP = document.querySelector('p.alert.alert-info');
  if (infoP && /Воспользуйтесь фильтром/i.test(infoP.textContent || '')) {
    infoP.classList.add('nd-order-info-box');
  }
}

// === ЗАДАЧА 5: Страница Система отчётности (/reports/) ===
function adaptReportsPageTask5() {
  if (!/\/reports(\/|$)/i.test(window.location.pathname)) return;

  var styleId = 'nd-reports-task5-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      '.list-report-select .bs-searchbox,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .bs-searchbox {' +
        'display: none !important;' +
        'height: 0 !important;' +
        'margin: 0 !important;' +
        'padding: 0 !important;' +
        'overflow: hidden !important;' +
      '}' +
      '.list-report-select.show .dropdown-menu,' +
      '.list-report-select.open .dropdown-menu,' +
      'body.nd-reports-page > .bs-container.bootstrap-select.show .dropdown-menu,' +
      'body.nd-reports-page > .bs-container.bootstrap-select.open .dropdown-menu {' +
        'position: fixed !important;' +
        'top: 126px !important;' +
        'left: 10px !important;' +
        'right: 10px !important;' +
        'bottom: 12px !important;' +
        'transform: none !important;' +
        '-webkit-transform: none !important;' +
        'width: calc(100vw - 20px) !important;' +
        'min-width: calc(100vw - 20px) !important;' +
        'max-width: calc(100vw - 20px) !important;' +
        'height: calc(100vh - 138px) !important;' +
        'max-height: calc(100vh - 138px) !important;' +
        'min-height: 260px !important;' +
        'z-index: 2147483647 !important;' +
        'background: #ffffff !important;' +
        'border: 1px solid #cbd5e1 !important;' +
        'border-radius: 10px !important;' +
        'box-shadow: 0 10px 28px rgba(15, 23, 42, 0.22) !important;' +
        'overflow: hidden !important;' +
        'padding: 0 !important;' +
        'margin: 0 !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.list-report-select .dropdown-menu .inner,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .dropdown-menu .inner {' +
        'position: static !important;' +
        'top: 0 !important;' +
        'left: 0 !important;' +
        'transform: none !important;' +
        'width: 100% !important;' +
        'height: 100% !important;' +
        'max-height: 100% !important;' +
        'min-height: 250px !important;' +
        'margin: 0 !important;' +
        'padding: 2px 0 !important;' +
        'overflow-y: auto !important;' +
        'overflow-x: hidden !important;' +
        '-webkit-overflow-scrolling: touch !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.list-report-select .dropdown-menu ul.dropdown-menu.inner,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .dropdown-menu ul.dropdown-menu.inner {' +
        'position: static !important;' +
        'border: none !important;' +
        'box-shadow: none !important;' +
      '}' +
      '.list-report-select .dropdown-menu li a,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .dropdown-menu li a {' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'font-size: 12px !important;' +
        'line-height: 1.25 !important;' +
        'padding: 7px 10px !important;' +
        'border-bottom: 1px solid #f1f5f9 !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.list-report-select .dropdown-menu li a span.text,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .dropdown-menu li a span.text {' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'display: block !important;' +
        'font-size: 12px !important;' +
        'line-height: 1.25 !important;' +
      '}' +
      '.list-report-select .dropdown-menu li.dropdown-header,' +
      'body.nd-reports-page > .bs-container.bootstrap-select .dropdown-menu li.dropdown-header {' +
        'font-size: 11px !important;' +
        'font-weight: 700 !important;' +
        'padding: 6px 10px 4px 10px !important;' +
        'white-space: normal !important;' +
        'background: #f8fafc !important;' +
      '}';
    document.head.appendChild(st);
  }

  document.body.classList.add('nd-reports-page');

  var searchInputs = document.querySelectorAll('.list-report-select .bs-searchbox input, body.nd-reports-page > .bs-container .bs-searchbox input');
  for (var i = 0; i < searchInputs.length; i++) {
    searchInputs[i].disabled = true;
  }

  var openMenus = document.querySelectorAll('.list-report-select.show > .dropdown-menu, .list-report-select.open > .dropdown-menu, body.nd-reports-page > .bs-container.show > .dropdown-menu');
  for (var j = 0; j < openMenus.length; j++) {
    openMenus[j].style.setProperty('top', '126px', 'important');
    openMenus[j].style.setProperty('left', '10px', 'important');
    openMenus[j].style.setProperty('width', 'calc(100vw - 20px)', 'important');
    openMenus[j].style.setProperty('transform', 'none', 'important');
  }
}

// === ЗАДАЧА 6: Личный кабинет (/acc/index) — скрытие плиток Инструкции и Главная ===
function adaptAccIndexTilesTask6() {
  if (!/\/acc\/index/i.test(window.location.pathname) && !document.querySelector('.personal_account_icons')) return;

  var tiles = document.querySelectorAll('.personal_account_icons > li.personal_account_icon');
  for (var i = 0; i < tiles.length; i++) {
    var li = tiles[i];
    var a = li.querySelector('a');
    var img = li.querySelector('img');
    var txt = (li.textContent || '').replace(/\s+/g, ' ').trim();
    var href = a ? (a.getAttribute('href') || '').trim() : '';
    var isBrokenImg = img && img.complete && img.naturalWidth === 0;
    if (
      /^(Инструкции|Главная)$/i.test(txt) ||
      /\/instr\/ilist/i.test(href) ||
      /\/acc\/index\/?$/i.test(href) ||
      href === '/' ||
      href === '/site/index' ||
      isBrokenImg
    ) {
      li.style.setProperty('display', 'none', 'important');
    }
  }
}

// === ЗАДАЧА 7: Страница Ученики (/journal/students/...) ===
function adaptJournalStudentsPageTask7() {
  if (!/\/journal\/students\//i.test(window.location.pathname)) return;

  var styleId = 'nd-journal-students-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      '.nd-students-subgroup-title {' +
        'display: block !important;' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'white-space: nowrap !important;' +
        'overflow: hidden !important;' +
        'text-overflow: ellipsis !important;' +
        'line-height: 1.25 !important;' +
        'margin: 4px 0 8px 0 !important;' +
        'padding: 4px 22px 4px 0 !important;' +
        'position: relative !important;' +
        'cursor: pointer !important;' +
        'pointer-events: auto !important;' +
        'user-select: none !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      '.nd-students-subgroup-title.is-truncated::after {' +
        'content: "ⓘ" !important;' +
        'position: absolute !important;' +
        'right: 2px !important;' +
        'top: 50% !important;' +
        'transform: translateY(-50%) !important;' +
        'font-size: 14px !important;' +
        'color: #2563eb !important;' +
        'font-weight: 700 !important;' +
      '}' +
      '.nd-students-subgroup-title * {' +
        'font-size: inherit !important;' +
        'white-space: nowrap !important;' +
        'pointer-events: none !important;' +
      '}' +
      '.nd-students-table-wrap {' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'overflow-x: hidden !important;' +
        'padding: 0 !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'table.nd-students-table {' +
        'border-collapse: separate !important;' +
        'border-spacing: 0 !important;' +
        'border-radius: 12px !important;' +
        'overflow: hidden !important;' +
        'border: 1px solid #e2e8f0 !important;' +
        'width: 100% !important;' +
        'max-width: 100% !important;' +
        'min-width: 0 !important;' +
        'table-layout: fixed !important;' +
        'margin-bottom: 8px !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'table.nd-students-table tr {' +
        'height: auto !important;' +
        'min-height: 0 !important;' +
      '}' +
      'body table.nd-students-table tbody td * { padding-top: 0 !important; padding-bottom: 0 !important; margin-top: 0 !important; margin-bottom: 0 !important; min-height: 0 !important; line-height: 1.15 !important; }' + 'body table.nd-students-table thead th,' +
      'table.nd-students-table td {' +
        'padding: 4px 6px !important;' +
        'height: auto !important;' +
        'min-height: 0 !important;' +
        'line-height: 1.22 !important;' +
        'vertical-align: middle !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'table.nd-students-table th:nth-child(1),' +
      'table.nd-students-table td:nth-child(1) {' +
        'width: 34px !important;' +
        'min-width: 34px !important;' +
        'max-width: 34px !important;' +
        'padding: 4px 2px !important;' +
        'text-align: center !important;' +
        'font-size: 11.5px !important;' +
        'white-space: nowrap !important;' +
      '}' +
      'table.nd-students-table th:nth-child(2),' +
      'table.nd-students-table td:nth-child(2) {' +
        'width: auto !important;' +
        'font-size: 12px !important;' +
        'white-space: normal !important;' +
        'word-break: break-word !important;' +
        'overflow-wrap: break-word !important;' +
        'text-align: left !important;' +
      '}' +
      'table.nd-students-table th:nth-child(2) { text-align: center !important; }' + 'table.nd-students-table th:nth-child(3),' +
      'table.nd-students-table td:nth-child(3) {' +
        'display: none !important;' +
      '}';
    document.head.appendChild(st);
  }

  function showSubgroupFullModal(fullText) {
    var old = document.getElementById('nd-group-modal-backdrop');
    if (old) old.remove();
    var backdrop = document.createElement('div');
    backdrop.id = 'nd-group-modal-backdrop';
    backdrop.style.cssText = 'position:fixed;top:0;left:0;right:0;bottom:0;background:rgba(15,23,42,0.55);z-index:2147483647;display:flex;align-items:center;justify-content:center;padding:16px;box-sizing:border-box;';
    var card = document.createElement('div');
    card.id = 'nd-group-modal-card';
    card.style.cssText = 'width:100%;max-width:328px;max-height:75vh;overflow-y:auto;overflow-x:hidden;background:#ffffff;border-radius:12px;padding:16px;box-shadow:0 12px 30px rgba(0,0,0,0.25);box-sizing:border-box;text-align:left;';
    var lbl = document.createElement('div');
    lbl.id = 'nd-group-modal-label';
    lbl.style.cssText = 'font-size:12px;font-weight:600;color:#64748b;margin-bottom:6px;';
    lbl.textContent = 'Полное наименование подгруппы';
    var txt = document.createElement('div');
    txt.id = 'nd-group-modal-text';
    txt.style.cssText = 'font-size:14px;line-height:1.4;color:#0f172a;white-space:normal;word-break:break-word;overflow-wrap:break-word;margin-bottom:14px;';
    txt.textContent = fullText.replace(/^\s*Подг?руппа\s*:\s*/i, '').trim();
    var btn = document.createElement('button');
    btn.id = 'nd-group-modal-close';
    btn.type = 'button';
    btn.style.cssText = 'width:100%;height:36px;border:none;border-radius:8px;background:#2563eb;color:#ffffff;font-size:13px;font-weight:600;cursor:pointer;';
    btn.textContent = 'Закрыть';
    backdrop.appendChild(card);
    card.appendChild(lbl);
    card.appendChild(txt);
    card.appendChild(btn);
    document.body.appendChild(backdrop);
  }

  if (!window.__ndStudentsModalCaptureBound) {
    window.__ndStudentsModalCaptureBound = true;
    var lastOpenTs = 0;
    var onDocCapture = function(e) {
      var closeBtn = e.target && e.target.closest ? e.target.closest('#nd-group-modal-close') : null;
      var backdrop = document.getElementById('nd-group-modal-backdrop');
      if (closeBtn || (backdrop && e.target === backdrop)) {
        e.preventDefault();
        e.stopPropagation();
        if (backdrop) backdrop.remove();
        return;
      }
      var titleEl = e.target && e.target.closest ? e.target.closest('.nd-students-subgroup-title') : null;
      if (titleEl) {
        e.preventDefault();
        e.stopPropagation();
        var now = Date.now();
        if (now - lastOpenTs < 300) return;
        lastOpenTs = now;
        showSubgroupFullModal((titleEl.textContent || '').trim());
      }
    };
    document.addEventListener('pointerdown', onDocCapture, true);
    document.addEventListener('click', onDocCapture, true);
  }

  var subEl = Array.prototype.slice.call(document.querySelectorAll('h1, h2, h3, h4, h5, p')).find(function(el) {
    var t = (el.textContent || '').trim();
    return el.offsetParent !== null && /^Подг?руппа\s*:/i.test(t) && t.length < 400;
  });
  if (subEl) {
    if (/Подруппа\s*:/i.test(subEl.innerHTML)) {
      subEl.innerHTML = subEl.innerHTML.replace(/Подруппа(\s*:)/i, 'Подгруппа$1');
    }
    subEl.classList.add('nd-students-subgroup-title');
    var maxW = (subEl.parentElement ? subEl.parentElement.clientWidth : 0) || (window.innerWidth - 32);
    var fs = 13.5;
    subEl.style.setProperty('font-size', fs + 'px', 'important');
    while (subEl.scrollWidth > maxW && fs > 11) {
      fs -= 0.5;
      subEl.style.setProperty('font-size', fs + 'px', 'important');
    }
    if (subEl.scrollWidth > subEl.clientWidth) {
      subEl.classList.add('is-truncated');
    } else {
      subEl.classList.remove('is-truncated');
    }
  }

  var tables = document.querySelectorAll('.programs-container table.table');
  for (var i = 0; i < tables.length; i++) {
    var ths = tables[i].querySelectorAll('th');
    if (ths.length >= 3 && /ФИО/i.test(ths[1].textContent || '')) {
      tables[i].classList.add('nd-students-table');
      if (tables[i].parentElement) {
        tables[i].parentElement.classList.add('nd-students-table-wrap');
      }
      if (/№\s*п\/п/i.test(ths[0].textContent || '')) {
        ths[0].textContent = '№';
      }
    }
  }
}

// === ЗАДАЧА 8: Модальное меню личного кабинета ===
function adaptAuthBurgerModalTask8() {
  var lkMenu = document.querySelector('li.dropdown.lk-link ul.dropdown-menu');
  if (!lkMenu) return;
  document.body.classList.add('nd-user-authorized');
  if (!document.getElementById('nd-auth-burger-modal-fix')) {
    var st = document.createElement('style');
    st.id = 'nd-auth-burger-modal-fix';
    st.textContent =
      'body.nd-user-authorized #bs-navbar-collapse-1, body.nd-user-authorized .nd-mobile-nav-list { display: none !important; }' +
      'body > #nd-lk-modal-backdrop { position: fixed !important; top: 0 !important; left: 0 !important; right: 0 !important; bottom: 0 !important; width: 100vw !important; height: 100vh !important; min-height: 100vh !important; max-height: 100vh !important; margin: 0 !important; transform: none !important; background: rgba(15,23,42,0.58) !important; z-index: 2147483647 !important; display: flex !important; align-items: center !important; justify-content: center !important; padding: 14px !important; box-sizing: border-box !important; }' +
      'body > #nd-lk-modal-backdrop > #nd-lk-modal-dialog { position: relative !important; top: auto !important; left: auto !important; transform: none !important; width: calc(100vw - 28px) !important; min-width: 0 !important; max-width: 332px !important; height: auto !important; min-height: 0 !important; max-height: 85vh !important; margin: 0 auto !important; padding: 0 !important; background: #fff !important; border-radius: 16px !important; box-shadow: 0 18px 40px rgba(15,23,42,0.3) !important; display: flex !important; flex-direction: column !important; overflow: hidden !important; box-sizing: border-box !important; }' +
      'body > #nd-lk-modal-backdrop #nd-lk-modal-header { display: flex !important; flex-direction: row !important; align-items: center !important; justify-content: space-between !important; text-align: left !important; width: 100% !important; height: 50px !important; min-height: 50px !important; max-height: 50px !important; padding: 0 14px !important; margin: 0 !important; background: #f8fafc !important; border-bottom: 1px solid #e2e8f0 !important; flex-shrink: 0 !important; box-sizing: border-box !important; }' +
      'body > #nd-lk-modal-backdrop #nd-lk-modal-title, body > #nd-lk-modal-backdrop #nd-lk-modal-title span { font-size: 14px !important; font-weight: 700 !important; line-height: 1.2 !important; color: #0f172a !important; display: inline-flex !important; align-items: center !important; justify-content: flex-start !important; text-align: left !important; gap: 8px !important; margin: 0 auto 0 0 !important; padding: 0 !important; width: auto !important; height: auto !important; min-height: 0 !important; }' + 'body > #nd-lk-modal-backdrop #nd-lk-modal-title i { font-size: 14px !important; line-height: 1 !important; margin: 0 !important; }' +
      'body > #nd-lk-modal-backdrop #nd-lk-modal-close { width: 32px !important; min-width: 32px !important; max-width: 32px !important; height: 32px !important; min-height: 32px !important; max-height: 32px !important; padding: 0 !important; margin: 0 !important; border: none !important; border-radius: 8px !important; background: #e2e8f0 !important; color: #334155 !important; font-size: 15px !important; font-weight: 700 !important; line-height: 1 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; flex-shrink: 0 !important; cursor: pointer !important; box-sizing: border-box !important; transform: none !important; }' +
      '#nd-lk-modal-body { width: 100% !important; flex: 1 1 auto !important; min-height: 0 !important; max-height: calc(85vh - 50px) !important; padding: 12px 16px 14px 16px !important; overflow-y: auto !important; overflow-x: hidden !important; -webkit-overflow-scrolling: touch !important; touch-action: pan-y !important; overscroll-behavior: contain !important; display: flex !important; flex-direction: column !important; justify-content: flex-start !important; align-items: stretch !important; gap: 7px !important; box-sizing: border-box !important; }' +
      'body #nd-lk-modal-body .nd-lk-modal-group { display: block !important; flex-shrink: 0 !important; width: 100% !important; height: auto !important; min-height: 22px !important; max-height: none !important; font-size: 11px !important; font-weight: 700 !important; line-height: 1.5 !important; text-transform: uppercase !important; letter-spacing: 0.04em !important; color: #64748b !important; padding: 8px 2px 6px 2px !important; margin: 0 0 2px 0 !important; overflow: visible !important; border: none !important; border-radius: 0 !important; background: transparent !important; box-shadow: none !important; text-align: left !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-item { display: flex !important; flex-shrink: 0 !important; flex-direction: row !important; align-items: center !important; justify-content: flex-start !important; gap: 10px !important; width: 100% !important; height: auto !important; min-height: 40px !important; max-height: none !important; padding: 9px 12px !important; margin: 0 !important; background: #f8fafc !important; border: 1px solid #e2e8f0 !important; border-radius: 10px !important; color: #1e293b !important; font-size: 13.5px !important; font-weight: 500 !important; line-height: 1.25 !important; text-align: left !important; text-decoration: none !important; box-sizing: border-box !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-item.is-active { background: #fef3c7 !important; border-color: #f59e0b !important; font-weight: 700 !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-item.is-logout { margin-top: 4px !important; background: #fef2f2 !important; border-color: #fecaca !important; color: #b91c1c !important; font-weight: 600 !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-item.is-logout .nd-lk-modal-icon, body #nd-lk-modal-backdrop .nd-lk-modal-item.is-logout .nd-lk-modal-txt { color: #b91c1c !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-icon { width: 20px !important; min-width: 20px !important; max-width: 20px !important; height: 20px !important; min-height: 20px !important; max-height: 20px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; flex-shrink: 0 !important; color: #2563eb !important; font-size: 16px !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-icon img { width: 18px !important; min-width: 18px !important; max-width: 18px !important; height: 18px !important; min-height: 18px !important; max-height: 18px !important; object-fit: contain !important; margin: 0 !important; padding: 0 !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-icon i { font-size: 16px !important; line-height: 1 !important; }' +
      'body #nd-lk-modal-backdrop .nd-lk-modal-txt { flex: 1 !important; font-size: 13.5px !important; line-height: 1.25 !important; text-align: left !important; white-space: normal !important; word-break: break-word !important; }';
    document.head.appendChild(st);
  }
  if (!window.__ndTask8Bound) {
    window.__ndTask8Bound = true;
    var lastTs = 0;
    var toggleModal = function() {
      var old = document.getElementById('nd-lk-modal-backdrop');
      if (old) { old.remove(); return; }
      var root = document.querySelector('li.dropdown.lk-link ul.dropdown-menu');
      if (!root) return;
      var bd = document.createElement('div'); bd.id = 'nd-lk-modal-backdrop';
      var dlg = document.createElement('div'); dlg.id = 'nd-lk-modal-dialog';
      var hdr = document.createElement('div'); hdr.id = 'nd-lk-modal-header';
      var ttl = document.createElement('div'); ttl.id = 'nd-lk-modal-title';
      var loginEl = Array.prototype.slice.call(root.querySelectorAll('li,div,span,p,b,strong')).find(function(el) {
        if (el.querySelector('a')) return false;
        var t = (el.textContent || '').trim();
        return t.length >= 3 && t.length <= 40 && t !== 'Организация';
      });
      ttl.style.cssText = 'font-size:14px !important;font-weight:700 !important;line-height:1.2 !important;color:#0f172a !important;display:inline-flex !important;align-items:center !important;gap:8px !important;margin:0 !important;padding:0 !important;height:auto !important;min-height:0 !important;'; ttl.innerHTML = '<i class="fa fa-user" style="color:#2563eb !important;font-size:14px !important;line-height:1 !important;margin:0 !important;"></i><span style="font-size:14px !important;font-weight:700 !important;line-height:1.2 !important;color:#0f172a !important;margin:0 !important;padding:0 !important;">' + (loginEl ? loginEl.textContent.trim() : 'Личный кабинет') + '</span>';
      var cls = document.createElement('div'); cls.id = 'nd-lk-modal-close'; cls.setAttribute('role', 'button'); cls.textContent = '✕'; cls.style.cssText = 'width:32px !important;min-width:32px !important;max-width:32px !important;height:32px !important;min-height:32px !important;max-height:32px !important;padding:0 !important;margin:0 !important;border-radius:8px !important;background:#e2e8f0 !important;color:#334155 !important;font-size:15px !important;font-weight:700 !important;line-height:1 !important;display:inline-flex !important;align-items:center !important;justify-content:center !important;flex-shrink:0 !important;cursor:pointer !important;box-sizing:border-box !important;';
      hdr.appendChild(ttl); hdr.appendChild(cls);
      var body = document.createElement('div'); body.id = 'nd-lk-modal-body';
      var cur = window.location.pathname.split('?')[0];
      if (cur.length > 1 && cur.slice(-1) === '/') cur = cur.slice(0, -1);
      var seen = {};
      root.querySelectorAll('li, .dropdown-header').forEach(function(node) {
        var a = node.tagName === 'A' ? node : node.querySelector('a');
        if (!a) {
          var gt = (node.textContent || '').trim();
          if (gt && gt !== (loginEl ? loginEl.textContent.trim() : '') && gt.length < 35) {
            var g = document.createElement('div'); g.className = 'nd-lk-modal-group'; g.textContent = gt; body.appendChild(g);
          }
          return;
        }
        var href = (a.getAttribute('href') || '').trim();
        var txt = (a.textContent || '').trim();
        if (!txt || !href || href === '#' || seen[href + txt]) return;
        seen[href + txt] = 1;
        var item = document.createElement('a'); item.className = 'nd-lk-modal-item'; item.href = href;
        var p = href;
        try { p = new URL(href, window.location.origin).pathname; } catch (e) {}
        if (p.length > 1 && p.slice(-1) === '/') p = p.slice(0, -1);
        if (p !== '/' && (cur === p || cur.indexOf(p + '/') === 0)) item.classList.add('is-active');
        if (/Выход|Выйти|logout/i.test(txt + href)) item.classList.add('is-logout');
        var ic = document.createElement('span'); ic.className = 'nd-lk-modal-icon';
        var img = a.querySelector('img'), fa = a.querySelector('i');
        if (img) ic.appendChild(img.cloneNode(true));
        else if (fa) ic.appendChild(fa.cloneNode(true));
        else ic.textContent = '•';
        var sp = document.createElement('span'); sp.className = 'nd-lk-modal-txt'; sp.textContent = txt;
        item.appendChild(ic); item.appendChild(sp); body.appendChild(item);
        var isParentMenu = /РОДИТЕЛЬ/i.test(root.textContent || '') || !!root.querySelector('a[href*="/parent/profile"], a[href*="/parent/child"]');
        if (isParentMenu && /Заявки на обучение/i.test(txt) && !seen['/searchКартотека']) {
          seen['/searchКартотека'] = 1;
          var kItem = document.createElement('a');
          kItem.className = 'nd-lk-modal-item';
          kItem.href = '/search';
          if (cur === '/search' || cur.indexOf('/search/') === 0) kItem.classList.add('is-active');
          var kIc = document.createElement('span'); kIc.className = 'nd-lk-modal-icon';
          kIc.innerHTML = '<svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" style="display:block;width:18px;height:18px;color:#94a3b8;"><circle cx="11" cy="11" r="7"></circle><line x1="20" y1="20" x2="16.2" y2="16.2"></line></svg>';
          var kSp = document.createElement('span'); kSp.className = 'nd-lk-modal-txt'; kSp.textContent = 'Картотека';
          kItem.appendChild(kIc); kItem.appendChild(kSp); body.appendChild(kItem);
        }
      });
      dlg.appendChild(hdr); dlg.appendChild(body); bd.appendChild(dlg); document.body.appendChild(bd); body.scrollTop = 0;
    };
    var onEv = function(e) {
      if (!document.querySelector('li.dropdown.lk-link ul.dropdown-menu')) return;
      var bd = document.getElementById('nd-lk-modal-backdrop');
      var modalLink = e.target && e.target.closest ? e.target.closest('#nd-lk-modal-backdrop a.nd-lk-modal-item') : null;
      if (modalLink) {
        var mHref = (modalLink.getAttribute('href') || '').trim();
if (mHref === '#loginForm') {
e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
var mBody = document.getElementById('nd-lk-modal-body');
var origEsia = document.querySelector('#loginForm a, #loginForm button');
if (mBody && origEsia) {
Array.prototype.slice.call(mBody.children).forEach(function(ch) {
ch.style.setProperty('display', 'none', 'important');
});
if (!document.getElementById('nd-esia-direct-btn')) {
var esiaBtn = document.createElement('a');
esiaBtn.id = 'nd-esia-direct-btn';
esiaBtn.href = origEsia.tagName === 'A' ? (origEsia.getAttribute('href') || '#') : '#';
esiaBtn.textContent = (origEsia.textContent || 'Вход через ГИС ЕЛК').trim();
esiaBtn.style.cssText = 'display:flex !important;align-items:center !important;justify-content:center !important;width:100% !important;height:44px !important;margin:6px 0 2px 0 !important;background:#1d63b8 !important;color:#ffffff !important;font-size:14px !important;font-weight:600 !important;border-radius:10px !important;text-decoration:none !important;box-shadow:0 4px 12px rgba(29,99,184,0.28) !important;transition:transform 0.09s ease !important;box-sizing:border-box !important;';
esiaBtn.addEventListener('pointerdown', function() { esiaBtn.style.setProperty('transform', 'translateY(2px) scale(0.98)', 'important'); });
esiaBtn.addEventListener('pointerup', function() { esiaBtn.style.setProperty('transform', 'none', 'important'); });
esiaBtn.addEventListener('click', function(ev) {
if (origEsia.tagName !== 'A' || !origEsia.getAttribute('href') || origEsia.getAttribute('href') === '#') {
ev.preventDefault();
origEsia.click();
}
});
mBody.appendChild(esiaBtn);
}
}
return;
}
}
if ((e.target && e.target.closest && e.target.closest('#nd-lk-modal-close')) || (bd && e.target === bd)) {
e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
if (bd) bd.remove();
return;
}
if (e.target && e.target.closest && e.target.closest('button.navbar-toggle, .menu-btn')) {
e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation();
var now = Date.now();
if (now - lastTs < 500) return;
lastTs = now;
toggleModal();
}
};
document.addEventListener('click', onEv, true);
}
}
// === ЗАДАЧА 9: Публичная главная страница (/) — крупные круги 3x2, компактные плитки, единый фон ===
function adaptPublicHomePageTask9() {
  if (window.location.pathname !== '/' && window.location.pathname !== '') return;

  var styleId = 'nd-public-home-task9-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      'html, body.nd-home-page {' +
        'min-height: 100vh !important;' +
        'background-color: #e6edf7 !important;' +
        'margin: 0 !important;' +
      '}' +
      'body.nd-home-page .nd-search-hero-box { width: calc(100% - 20px) !important; max-width: calc(100% - 20px) !important; margin: 10px auto 8px auto !important; padding: 12px 12px !important; box-sizing: border-box !important; }' + 'body.nd-home-page {' +
        'display: flex !important;' +
        'flex-direction: column !important;' +
      '}' +
      'body.nd-home-page .nd-lk-tiles-parent .directions,' +
      'body.nd-home-page div.directions {' +
        'display: grid !important;' +
        'visibility: visible !important;' +
        'opacity: 1 !important;' +
        'grid-template-columns: repeat(3, minmax(0, 1fr)) !important;' +
        'gap: 10px 6px !important;' +
        'width: 100% !important;' +
        'height: auto !important;' +
        'min-height: 0 !important;' +
        'padding: 6px 2px 8px 2px !important;' +
        'margin: 0 !important;' +
        'background: transparent !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body.nd-home-page .directions > a.title {' +
        'display: flex !important;' +
        'flex-direction: column !important;' +
        'align-items: center !important;' +
        'justify-content: flex-start !important;' +
        'width: 100% !important;' +
        'min-width: 0 !important;' +
        'max-width: 100% !important;' +
        'height: auto !important;' +
        'min-height: 0 !important;' +
        'padding: 0 !important;' +
        'margin: 0 !important;' +
        'background: transparent !important;' +
        'border: none !important;' +
        'box-shadow: none !important;' +
        'text-align: center !important;' +
        'text-decoration: none !important;' +
      '}' +
      'body.nd-home-page .directions > a.title .direction {' +
        'width: 76px !important;' +
        'height: 76px !important;' +
        'min-width: 76px !important;' +
        'min-height: 76px !important;' +
        'max-width: 76px !important;' +
        'max-height: 76px !important;' +
        'border-radius: 50% !important;' +
        'background-size: cover !important;' +
        'background-position: center center !important;' +
        'background-repeat: no-repeat !important;' +
        'border: 2.5px solid #ffffff !important;' +
        'box-shadow: 0 5px 14px rgba(30, 58, 138, 0.16) !important;' +
        'overflow: hidden !important;' +
        'margin: 0 auto 5px auto !important;' +
        'padding: 0 !important;' +
        'position: relative !important;' +
        'box-sizing: border-box !important;' +
      '}' +
      'body.nd-home-page .directions > a.title .direction::before,' +
      'body.nd-home-page .directions > a.title .direction::after {' +
        'display: none !important;' +
        'content: none !important;' +
      '}' +
      'body.nd-home-page .directions > a.title .nd-dir-caption {' +
        'display: block !important;' +
        'width: 100% !important;' +
        'max-width: 108px !important;' +
        'font-size: 10px !important;' +
        'font-weight: 600 !important;' +
        'line-height: 1.15 !important;' +
        'color: #1e293b !important;' +
        'text-align: center !important;' +
        'white-space: normal !important;' +
        'word-break: normal !important;' +
        'overflow-wrap: break-word !important;' +
        'margin: 0 !important;' +
        'padding: 0 1px !important;' +
        'text-shadow: none !important;' +
        'position: static !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3 {' + 'margin-top: 26px !important;' +
        'margin-bottom: 6px !important;' +
        'gap: 6px !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3 > * {' +
        'min-height: 72px !important;' +
        'padding: 7px 4px !important;' +
        'gap: 4px !important;' +
        'border-radius: 10px !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3 * {' +
        'font-size: 9.5px !important;' +
        'line-height: 1.14 !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3 > * img,' +
      'body.nd-home-page .nd-grid-3 > * svg {' +
        'max-width: 14px !important;' +
        'max-height: 14px !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3-certs {' + 'margin-top: 0 !important;' +
        'margin-bottom: 6px !important;' +
        'gap: 6px !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3-certs > * {' +
        'min-height: 82px !important;' +
        'padding: 7px 5px 5px 6px !important;' +
        'border-radius: 10px !important;' +
      '}' +
      'body.nd-home-page .nd-grid-3-certs * {' +
        'font-size: 9.5px !important;' +
        'line-height: 1.14 !important;' +
      '}' +
      'body.nd-home-page > footer,' +
      'body.nd-home-page > .footer,' +
      'body.nd-home-page .nd-footer-root {' +
        'margin-top: auto !important;' +
        'width: 100% !important;' +
      '}' +
      'body.nd-home-page #toTop,' +
      'body.nd-home-page .to-top,' +
      'body.nd-home-page .scroll-top,' +
      'body.nd-home-page .scrollup,' +
      'body.nd-home-page .btn-up,' +
      'body.nd-home-page [class*="scroll-to-top"],' +
      'body.nd-home-page [id*="toTop"] {' +
        'display: none !important;' +
        'visibility: hidden !important;' +
        'opacity: 0 !important;' +
        'pointer-events: none !important;' +
      '}';
    document.head.appendChild(st);
  }

  document.body.classList.add('nd-home-page'); var shBox = document.querySelector('.nd-search-hero-box'); if (shBox) { shBox.style.setProperty('display', 'flex', 'important'); shBox.style.setProperty('visibility', 'visible', 'important'); shBox.style.setProperty('opacity', '1', 'important'); shBox.style.setProperty('height', 'auto', 'important'); }

  var hiddenDirs = document.querySelectorAll('.nd-hidden-dirs');
  for (var h = 0; h < hiddenDirs.length; h++) {
    hiddenDirs[h].classList.remove('nd-hidden-dirs');
  }

  var pageBgEls = [document.querySelector('.nd-search-hero-box')?.parentElement, document.querySelector('.nd-grid-3')?.parentElement, document.querySelector('.nd-grid-3-certs')?.parentElement, document.querySelector('.directions')?.parentElement]; for (var p = 0; p < pageBgEls.length; p++) { var bgEl = pageBgEls[p]; while (bgEl && bgEl !== document.body && !bgEl.matches('header, nav, .nd-header-root, footer, .footer, .nd-footer-root')) { bgEl.style.setProperty('background', '#e6edf7', 'important'); bgEl.style.setProperty('background-color', '#e6edf7', 'important'); if (bgEl.parentElement && bgEl.parentElement.children.length === 1) { bgEl = bgEl.parentElement; } else { break; } } } var dirBox = document.querySelector('.directions');
  if (dirBox) {
    dirBox.style.setProperty('display', 'grid', 'important');
    dirBox.style.setProperty('grid-template-columns', 'repeat(3, minmax(0, 1fr))', 'important');
    dirBox.style.setProperty('gap', '10px 6px', 'important');
  }

  var dirLinks = document.querySelectorAll('.directions > a.title');
  for (var i = 0; i < dirLinks.length; i++) {
    var link = dirLinks[i];
    var h4 = link.querySelector('.direction h4');
    if (h4 && !link.querySelector('.nd-dir-caption')) {
      var cap = document.createElement('span');
      cap.className = 'nd-dir-caption';
      var rawTxt = (h4.textContent || '').trim();
      if (/^Естественнонаучная$/i.test(rawTxt)) {
        rawTxt = 'Естественно-научная';
      }
      cap.textContent = rawTxt;
      h4.style.setProperty('display', 'none', 'important');
      link.appendChild(cap);
    }
  }

  var footerEl = document.querySelector('footer, .footer, .nd-footer-root');
  if (footerEl) {
    var topWrap = footerEl;
    while (topWrap.parentElement && topWrap.parentElement !== document.body) {
      topWrap = topWrap.parentElement;
    }
    if (topWrap && topWrap !== document.body) {
      topWrap.style.setProperty('margin-top', 'auto', 'important');
    }
  }

  var fixedBtns = document.querySelectorAll('a, button, div, span');
  for (var j = 0; j < fixedBtns.length; j++) {
    var el = fixedBtns[j];
    if (el.id === 'nd-lk-modal-backdrop' || el.closest('#nd-lk-modal-backdrop')) continue;
    var cs = window.getComputedStyle(el);
    if (cs.position === 'fixed') {
      var rect = el.getBoundingClientRect();
      if (rect.width > 24 && rect.width < 72 && rect.height > 24 && rect.height < 72 && rect.bottom > window.innerHeight - 120 && rect.right > window.innerWidth - 100) {
        el.style.setProperty('display', 'none', 'important');
      }
    }
  }
}

// === ЗАДАЧА 10: Страница Вход в систему (/login) — футер к низу, однородный фон, тактильная кнопка ===
function adaptLoginPageTask10() {
  if (!/^\/login\/?$/i.test(window.location.pathname)) return;

  var styleId = 'nd-login-page-task10-fix';
  if (!document.getElementById(styleId)) {
    var st = document.createElement('style');
    st.id = styleId;
    st.textContent =
      'html, body.nd-login-page {' +
        'min-height: 100vh !important;' +
        'background: #e6edf7 !important;' +
        'background-color: #e6edf7 !important;' +
        'margin: 0 !important;' +
      '}' +
      'body.nd-login-page {' +
        'display: flex !important;' +
        'flex-direction: column !important;' +
      '}' +
      'body.nd-login-page .nd-login-visible-card {' +
        'margin-top: 64px !important;' +
        'margin-bottom: 16px !important;' +
      '}' +
      'body.nd-login-page .nd-login-visible-card .black-blue-button,' +
      'body.nd-login-page .nd-login-visible-card button[type="submit"],' +
      'body.nd-login-page .nd-login-visible-card input[type="submit"] {' +
        'transition: transform 0.09s ease, box-shadow 0.09s ease, filter 0.12s ease !important;' +
        'box-shadow: 0 5px 12px rgba(29, 78, 216, 0.28) !important;' +
        'transform: translateY(0) scale(1) !important;' +
        'user-select: none !important;' +
        '-webkit-tap-highlight-color: transparent !important;' +
      '}' +
      'body.nd-login-page .nd-login-visible-card .black-blue-button:active,' +
      'body.nd-login-page .nd-login-visible-card .black-blue-button.nd-btn-pressed,' +
      'body.nd-login-page .nd-login-visible-card button[type="submit"]:active,' +
      'body.nd-login-page .nd-login-visible-card button[type="submit"].nd-btn-pressed {' +
        'transform: translateY(3px) scale(0.975) !important;' +
        'box-shadow: 0 1px 3px rgba(29, 78, 216, 0.22) !important;' +
        'filter: brightness(0.93) !important;' +
      '}' +
      'body.nd-login-page > footer,' +
      'body.nd-login-page > .footer,' +
      'body.nd-login-page .nd-footer-root {' +
        'margin-top: auto !important;' +
        'width: 100% !important;' +
      '}' +
      'body.nd-login-page #toTop,' +
      'body.nd-login-page .to-top,' +
      'body.nd-login-page .scroll-top,' +
      'body.nd-login-page .scrollup,' +
      'body.nd-login-page .btn-up,' +
      'body.nd-login-page [class*="scroll-to-top"],' +
      'body.nd-login-page [id*="toTop"] {' +
        'display: none !important;' +
        'visibility: hidden !important;' +
        'opacity: 0 !important;' +
        'pointer-events: none !important;' +
      '}';
    document.head.appendChild(st);
  }

  document.body.classList.add('nd-login-page');

  var visibleForms = Array.prototype.slice.call(document.querySelectorAll('form')).filter(function(f) {
    return !f.closest('header') && f.offsetHeight > 0;
  });
  var formEl = visibleForms[0];
  if (formEl) {
    var cardBox = formEl.closest('.nd-lk-modal-card') || formEl;
    cardBox.classList.add('nd-login-visible-card');
    cardBox.style.setProperty('margin-top', '64px', 'important');

    var wrap = cardBox.parentElement;
    while (wrap && wrap !== document.body && !wrap.matches('header, nav, .nd-header-root, footer, .footer, .nd-footer-root')) {
      wrap.style.setProperty('background', '#e6edf7', 'important');
      wrap.style.setProperty('background-color', '#e6edf7', 'important');
      wrap = wrap.parentElement;
    }

    var submitBtn = formEl.querySelector('.black-blue-button, button[type="submit"], input[type="submit"]');
    if (submitBtn && !submitBtn.dataset.ndPressBound) {
      submitBtn.dataset.ndPressBound = '1';
      var pressOn = function() { submitBtn.classList.add('nd-btn-pressed'); };
      var pressOff = function() { submitBtn.classList.remove('nd-btn-pressed'); };
      submitBtn.addEventListener('pointerdown', pressOn);
      submitBtn.addEventListener('touchstart', pressOn, { passive: true });
      submitBtn.addEventListener('pointerup', pressOff);
      submitBtn.addEventListener('pointercancel', pressOff);
      submitBtn.addEventListener('pointerleave', pressOff);
      submitBtn.addEventListener('touchend', pressOff);
      submitBtn.addEventListener('touchcancel', pressOff);
    }
  }

  var footerEl = document.querySelector('footer, .footer, .nd-footer-root');
  if (footerEl) {
    var topWrap = footerEl;
    while (topWrap.parentElement && topWrap.parentElement !== document.body) {
      topWrap = topWrap.parentElement;
    }
    if (topWrap && topWrap !== document.body) {
      topWrap.style.setProperty('margin-top', 'auto', 'important');
    }
  }

  var fixedBtns = document.querySelectorAll('a, button, div, span');
  for (var i = 0; i < fixedBtns.length; i++) {
    var el = fixedBtns[i];
    var cs = window.getComputedStyle(el);
    if (cs.position === 'fixed') {
      var rect = el.getBoundingClientRect();
      if (rect.width > 24 && rect.width < 72 && rect.height > 24 && rect.height < 72 && rect.bottom > window.innerHeight - 120 && rect.right > window.innerWidth - 100) {
        el.style.setProperty('display', 'none', 'important');
      }
    }
  }
}


// === ÐÐÐÐÐ§Ð 11: Ð¡ÑÑÐ°Ð½Ð¸ÑÐ° ÐÐµÐ´Ð°Ð³Ð¾Ð³Ð¸ (/teachers/list/_tch) ===
function adaptTeachersListPageTask11() {
  var p = window.location.pathname.toLowerCase();
  var isPage = p.indexOf("/teachers/list/") === 0;
  if (!isPage) {
    if (document.body) document.body.classList.remove("nd-teachers-list-page");
    return;
  }
  if (document.body) document.body.classList.add("nd-teachers-list-page");

  var styleId = "nd-teachers-list-task11-fix";
  if (!document.getElementById(styleId)) {
    var oldSt = document.getElementById(styleId); if (oldSt) oldSt.remove(); var oldSt = document.getElementById(styleId); if (oldSt) oldSt.remove(); var st = document.createElement("style"); st.id = styleId;
    st.textContent =
      "html:has(body.nd-teachers-list-page), body.nd-teachers-list-page {" +
        "min-height: 100vh !important;" +
        "min-height: 100dvh !important;" +
        "background: #e6edf7 !important;" +
        "background-color: #e6edf7 !important;" +
        "margin: 0 !important;" +
        "padding: 0 !important;" +
      "}" +
      "body.nd-teachers-list-page {" +
        "display: flex !important;" +
        "flex-direction: column !important;" +
      "}" +
      "body.nd-teachers-list-page > section, body.nd-teachers-list-page > main, body.nd-teachers-list-page > .container, body.nd-teachers-list-page > .container-fluid, body.nd-teachers-list-page .nd-tch-bg-wrap {" +
        "flex: 1 0 auto !important;" +
        "width: 100% !important;" +
        "max-width: 100% !important;" +
        "background: #e6edf7 !important;" +
        "background-color: #e6edf7 !important;" +
        "margin-bottom: 0 !important;" +
        "padding-left: 0 !important;" +
        "padding-right: 0 !important;" +
        "padding-bottom: 12px !important;" +
        "border: none !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page > #searchForm, body.nd-teachers-list-page > .white-header-block {" +
        "display: none !important;" +
      "}" +
      "body.nd-teachers-list-page .breadcrumbs, body.nd-teachers-list-page .breadcrumb {" +
        "padding-left: 8px !important;" +
        "padding-right: 8px !important;" +
        "margin-top: 4px !important;" +
        "margin-bottom: 8px !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list {" +
        "display: block !important;" +
        "width: calc(100vw - 8px) !important;" +
        "max-width: calc(100vw - 8px) !important;" +
        "min-width: 0 !important;" +
        "margin: 0 auto !important;" +
        "padding: 0 !important;" +
        "overflow: visible !important;" +
        "background: transparent !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table {" +
        "display: block !important;" +
        "width: 100% !important;" +
        "max-width: 100% !important;" +
        "min-width: 0 !important;" +
        "margin: 0 !important;" +
        "padding: 0 !important;" +
        "border: none !important;" +
        "background: transparent !important;" +
        "overflow: visible !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > thead {" +
        "display: none !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody {" +
        "display: flex !important;" +
        "flex-direction: column !important;" +
        "gap: 10px !important;" +
        "width: 100% !important;" +
        "max-width: 100% !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr {" +
        "display: flex !important;" +
        "flex-direction: column !important;" +
        "align-items: stretch !important;" +
        "width: 100% !important;" +
        "max-width: 100% !important;" +
        "margin: 0 !important;" +
        "padding: 10px 12px !important;" +
        "background: #ffffff !important;" +
        "border: 1px solid #dbe4ee !important;" +
        "border-radius: 12px !important;" +
        "box-shadow: 0 2px 6px rgba(15, 23, 42, 0.05) !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td {" +
        "display: block !important;" +
        "width: 100% !important;" +
        "max-width: 100% !important;" +
        "min-width: 0 !important;" +
        "padding: 6px 0 !important;" +
        "margin: 0 !important;" +
        "border: none !important;" +
        "border-bottom: 1px solid #f1f5f9 !important;" +
        "background: transparent !important;" +
        "font-size: 13px !important;" +
        "line-height: 1.32 !important;" +
        "color: #0f172a !important;" +
        "text-align: left !important;" +
        "white-space: normal !important;" +
        "word-break: break-word !important;" +
        "overflow-wrap: anywhere !important;" +
        "box-sizing: border-box !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td:last-child {" +
        "border-bottom: none !important;" +
        "padding-bottom: 2px !important;" +
      "}body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td[data-nd-has-el] {display: flex !important;flex-direction: row !important;flex-wrap: wrap !important;justify-content: flex-end !important;align-items: center !important;gap: 6px !important;text-align: right !important;}body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td[data-nd-has-el]::before {flex: 0 0 100% !important;width: 100% !important;text-align: right !important;margin-bottom: 4px !important;}body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td[data-nd-has-el] > * {display: inline-flex !important;flex-direction: row !important;align-items: center !important;justify-content: flex-end !important;gap: 6px !important;margin: 0 !important;width: auto !important;}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td::before {" +
        "content: attr(data-nd-label);" +
        "display: block !important;" +
        "width: 100% !important;" +
        "font-size: 11px !important;" +
        "font-weight: 600 !important;" +
        "line-height: 1.2 !important;" +
        "color: #64748b !important;" +
        "margin: 0 0 2px 0 !important;" +
        "white-space: normal !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td:empty:not([data-nd-has-el]) {" +
        "color: #94a3b8 !important;" +
      "}" +
      "body.nd-teachers-list-page .teachers-block-list > table > tbody > tr > td:empty:not([data-nd-has-el])::after {content: \"\\2014\";font-size: 12.5px !important;color: #94a3b8 !important;}" +
      "body.nd-teachers-list-page > footer, body.nd-teachers-list-page > .footer, body.nd-teachers-list-page > .nd-footer-root {" +
        "margin-top: auto !important;" +
        "margin-bottom: 0 !important;" +
        "flex-shrink: 0 !important;" +
        "width: 100% !important;" +
      "}" +
      "body.nd-teachers-list-page .nd-scroll-top-btn {" +
        "display: none !important;" +
      "}";
    document.head.appendChild(st);
  }

  var tbl = document.querySelector(".teachers-block-list table");
  if (tbl) {
    var headers = Array.prototype.map.call(tbl.querySelectorAll("thead th"), function(th) {
      return (th.textContent || "").replace(/\s+/g, " ").trim();
    });
    tbl.querySelectorAll("tbody tr").forEach(function(tr) {
      var tds = tr.querySelectorAll("td");
      for (var i = 0; i < tds.length; i++) {
        var lbl = headers[i] || "";
        if (lbl && tds[i].getAttribute("data-nd-label") !== lbl) {
          tds[i].setAttribute("data-nd-label", lbl);
        }
        if (tds[i].children.length > 0) {
          tds[i].setAttribute("data-nd-has-el", "1");
        }
      }
    });

    var wrap = tbl.parentElement;
    while (wrap && wrap !== document.body && !wrap.matches("header, nav, .nd-header-root, footer, .footer, .nd-footer-root")) {
      wrap.classList.add("nd-tch-bg-wrap");
      wrap.style.setProperty("background", "#e6edf7", "important");
      wrap.style.setProperty("background-color", "#e6edf7", "important");
      wrap = wrap.parentElement;
    }
  }

  var footerEl = document.querySelector("footer, .footer, .nd-footer-root");
  if (footerEl) {
    var topWrap = footerEl;
    while (topWrap.parentElement && topWrap.parentElement !== document.body) {
      topWrap = topWrap.parentElement;
    }
    if (topWrap && topWrap !== document.body) {
      topWrap.style.setProperty("margin-top", "auto", "important");
    }
  }
}

(function ndCleanMasterFix() {
  function runAll() {
    try { adaptTeachersListPageTask11(); } catch (e) {}
    try { adaptLoginPageTask10(); } catch (e) {}
    try { adaptPublicHomePageTask9(); } catch (e) {}
    try { adaptAuthBurgerModalTask8(); var mt = document.getElementById('nd-lk-modal-title'); if (mt) { mt.style.setProperty('font-size', '14px', 'important'); mt.querySelectorAll('*').forEach(function(x){ x.style.setProperty('font-size', '14px', 'important'); }); } var mc = document.getElementById('nd-lk-modal-close'); if (mc) { mc.style.setProperty('width', '32px', 'important'); mc.style.setProperty('height', '32px', 'important'); mc.style.setProperty('font-size', '15px', 'important'); } } catch (e) {}
    try { adaptJournalStudentsPageTask7(); } catch (e) {}
    try { adaptAccIndexTilesTask6(); } catch (e) {}
    try { adaptReportsPageTask5(); } catch (e) {}
    try { adaptOrdersPageTask4(); } catch (e) {}
    try { adaptOrgsListPage(); } catch (e) {}
    try { adaptJournalArchivePage(); } catch (e) {}
    try { adaptJournalListPage(); } catch (e) {}
    try { adaptJournalScheduleTablePage(); } catch (e) {}
    try { adaptJournalTopicsPage(); } catch (e) {}
    try {
      var st = document.getElementById('nd-master-st') || document.createElement('style');
      st.id = 'nd-master-st';
      st.textContent = [
        'body .org3 { display: block !important; position: static !important; width: 100% !important; height: auto !important; max-height: none !important; overflow: visible !important; padding: 0 4px !important; box-sizing: border-box !important; }',
        'body .org3 .grid-item { display: block !important; position: static !important; top: auto !important; left: auto !important; transform: none !important; width: 100% !important; height: auto !important; max-height: none !important; overflow: visible !important; margin: 0 !important; padding: 0 !important; }',
        'body .org3 .panel, body .org3 .panel-default { display: block !important; position: relative !important; width: 100% !important; height: auto !important; max-height: none !important; overflow: hidden !important; margin: 0 0 6px 0 !important; padding: 0 !important; border: 1px solid #d5dfe9 !important; border-radius: 12px !important; background: #ffffff !important; box-shadow: 0 2px 6px rgba(15, 23, 42, 0.05) !important; box-sizing: border-box !important; }',
        'html body .org3 .panel > .panel-heading { display: flex !important; align-items: center !important; justify-content: space-between !important; position: relative !important; width: 100% !important; height: 34px !important; min-height: 34px !important; max-height: 34px !important; padding: 0 46px 0 16px !important; margin: 0 !important; background: #ffffff !important; border: none !important; border-radius: 12px !important; font-size: 14px !important; font-weight: 600 !important; line-height: 1.2 !important; box-sizing: border-box !important; cursor: pointer !important; }',
        'body .org3 .panel-heading > * { display: flex !important; align-items: center !important; height: 100% !important; margin: 0 !important; padding: 0 !important; }',
        'html body .org3 .panel > .panel-heading::after { width: 22px !important; height: 22px !important; font-size: 11px !important; position: absolute !important; right: 14px !important; top: 50% !important; transform: translateY(-50%) !important; margin: 0 !important; }',
        'body .org3 .panel-body.nd-acc-open { display: block !important; height: auto !important; max-height: none !important; overflow: visible !important; visibility: visible !important; opacity: 1 !important; padding: 12px 16px 14px 16px !important; border-top: 1px solid #eef2f6 !important; background: #ffffff !important; }',
        'body .org3 .panel-body.nd-acc-closed { display: none !important; height: 0px !important; overflow: hidden !important; padding: 0px !important; }',
        'body .programs-container .tab-content ul.nav { width: calc(100% - 16px) !important; margin-left: 8px !important; margin-right: 8px !important; box-sizing: border-box !important; }',
        '#datatable_wrapper .dataTables_scroll, #datatable_wrapper .dataTables_scrollHead, #datatable_wrapper .dataTables_scrollBody { display: block !important; width: 100% !important; max-width: 100% !important; overflow: hidden !important; }',
        '#datatable_wrapper .dataTables_scrollHeadInner, #datatable_wrapper table, #datatable { display: table !important; width: 100% !important; min-width: 0 !important; max-width: 100% !important; table-layout: auto !important; }',
        'html body #datatable_wrapper table tr > th:first-child, html body #datatable_wrapper table tr > td:first-child, html body #datatable tr > th:first-child, html body #datatable tr > td:first-child { width: 115px !important; min-width: 115px !important; max-width: 115px !important; text-align: left !important; }',
        'html body #datatable_wrapper table tr > th:last-child, html body #datatable_wrapper table tr > td:last-child, html body #datatable tr > th:last-child, html body #datatable tr > td:last-child { display: table-cell !important; visibility: visible !important; opacity: 1 !important; width: auto !important; text-align: right !important; padding-right: 8px !important; }',
        '#datatable td:last-child .button-group, #datatable td:last-child .but { display: inline-flex !important; visibility: visible !important; opacity: 1 !important; position: static !important; align-items: center !important; justify-content: flex-end !important; gap: 6px !important; }',
        '#datatable td:last-child a, #datatable td:last-child button { display: inline-flex !important; visibility: visible !important; opacity: 1 !important; position: static !important; align-items: center !important; justify-content: center !important; width: 34px !important; min-width: 34px !important; height: 34px !important; padding: 0 !important; margin: 0 !important; border-radius: 8px !important; }',
        '#datatable_sch_templates_schedule_wrapper .dataTables_scroll, #datatable_sch_templates_schedule_wrapper .dataTables_scrollBody, #datatable_sch_templates_schedule_wrapper .table-responsive, #activeTemplates .table-wrap-account { display: block !important; width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
        '#datatable_sch_templates_schedule_wrapper table, #datatable_sch_templates_schedule { width: max-content !important; min-width: 100% !important; table-layout: auto !important; }',
        '#datatable_sch_templates_schedule th, #datatable_sch_templates_schedule td { min-width: 85px !important; max-width: 115px !important; white-space: normal !important; word-break: break-word !important; font-size: 11px !important; padding: 6px 4px !important; text-align: center !important; }',
        '#datatable_sch_templates_schedule th:first-child, #datatable_sch_templates_schedule td:first-child { min-width: 130px !important; max-width: 150px !important; text-align: left !important; }',
        '.nd-is-group-view table.detail-view, .nd-is-group-view table.detail-view tbody { display: block !important; width: 100% !important; max-width: 100% !important; box-sizing: border-box !important; }',
        '.nd-is-group-view table.detail-view colgroup { display: none !important; }',
        '.nd-is-group-view table.detail-view tr.nd-profile-field-row { display: flex !important; flex-direction: column !important; width: 100% !important; padding: 8px 12px !important; box-sizing: border-box !important; }',
        '.nd-is-group-view table.detail-view td.nd-profile-field-label { display: block !important; width: 100% !important; padding: 0 0 3px 0 !important; font-size: 11.5px !important; color: #64748b !important; white-space: normal !important; text-align: left !important; }',
        '.nd-is-group-view table.detail-view td.nd-profile-field-val { display: block !important; width: 100% !important; padding: 0 !important; font-size: 13.5px !important; color: #0f172a !important; white-space: normal !important; word-break: break-word !important; text-align: left !important; }',
        '.nd-is-group-view table.detail-view td.nd-profile-field-val a, .nd-is-group-view table.detail-view td.nd-profile-field-val * { width: auto !important; min-width: 0 !important; max-width: 100% !important; height: auto !important; font-size: 13.5px !important; line-height: 1.3 !important; color: #1d4ed8 !important; margin-left: 0 !important; padding-left: 0 !important; text-align: left !important; display: inline !important; visibility: visible !important; opacity: 1 !important; }',
        'html:has(body.nd-acc-home-page) { min-height: 100vh !important; height: auto !important; background: #eef3f8 !important; }',
        'body.nd-acc-home-page { min-height: 100vh !important; min-height: 100dvh !important; display: flex !important; flex-direction: column !important; background: #eef3f8 !important; }',
        'body.nd-acc-home-page > #searchForm, body.nd-acc-home-page > .white-header-block { display: none !important; }',
        'body.nd-acc-home-page > section.personal_account { flex: 1 0 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 16px !important; background: #eef3f8 !important; border: none !important; }',
        'body.nd-acc-home-page #services.personal_account_icons { background: #eef3f8 !important; }',
        'body.nd-acc-home-page > footer, body.nd-acc-home-page > .footer, body.nd-acc-home-page > .nd-footer-root { margin-top: auto !important; margin-bottom: 0 !important; flex-shrink: 0 !important; width: 100% !important; }',
        'body.nd-acc-home-page .nd-scroll-top-btn { display: none !important; opacity: 0 !important; visibility: hidden !important; pointer-events: none !important; }',
        '#user_dtl { display: table !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; table-layout: fixed !important; border-collapse: collapse !important; }',
        '#user_dtl colgroup { display: none !important; }',
        '#user_dtl tr > td:first-child:not([colspan]), #user_dtl td.nd-profile-field-label:not([colspan]) { width: 46% !important; max-width: 46% !important; min-width: 0 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; line-height: 1.25 !important; padding: 7px 8px !important; vertical-align: middle !important; }',
        '#user_dtl tr > td:last-child:not([colspan]), #user_dtl td.nd-profile-field-val:not([colspan]) { width: 54% !important; max-width: 54% !important; min-width: 0 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; line-height: 1.25 !important; padding: 7px 8px !important; vertical-align: middle !important; }',
        '#user_dtl td[colspan] { width: 100% !important; white-space: normal !important; padding: 8px !important; }',
        'body.nd-parent-profile-update h4.close.page-header { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
        'html:has(body.nd-parent-child-page) { min-height: 100vh !important; height: auto !important; background: #f3f5fb !important; }',
        'body.nd-parent-child-page { min-height: 100vh !important; min-height: 100dvh !important; display: flex !important; flex-direction: column !important; background: #f3f5fb !important; }',
        'body.nd-parent-child-page > #searchForm, body.nd-parent-child-page > .white-header-block { display: none !important; }',
        'body.nd-parent-child-page > section.programs { flex: 1 0 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 16px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-parent-child-page > footer, body.nd-parent-child-page > .footer, body.nd-parent-child-page > .nd-footer-root { margin-top: auto !important; margin-bottom: 0 !important; flex-shrink: 0 !important; width: 100% !important; }',
        'body.nd-parent-child-page h4.close.page-header { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
        'body.nd-parent-child-page #datatable td.nd-btn-grid-2x2, body.nd-parent-child-page #datatable td.tbl-btn-margin-15 { display: grid !important; grid-template-columns: repeat(2, 34px) !important; gap: 6px !important; align-items: center !important; justify-content: start !important; width: auto !important; min-width: 82px !important; padding: 6px 6px !important; }',
        'body.nd-parent-child-page #datatable td.nd-btn-grid-2x2 > a, body.nd-parent-child-page #datatable td.nd-btn-grid-2x2 > button, body.nd-parent-child-page #datatable td.tbl-btn-margin-15 > a, body.nd-parent-child-page #datatable td.tbl-btn-margin-15 > button { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 34px !important; min-width: 34px !important; max-width: 34px !important; height: 34px !important; min-height: 34px !important; max-height: 34px !important; padding: 0 !important; margin: 0 !important; float: none !important; }',
        'body.nd-scroll-not-needed .nd-scroll-top-btn { display: none !important; opacity: 0 !important; visibility: hidden !important; pointer-events: none !important; }',
        'body.nd-parent-child-page #datatable th:nth-child(6), body.nd-parent-child-page #datatable td:nth-child(6) { width: 48px !important; min-width: 48px !important; max-width: 48px !important; padding-left: 4px !important; padding-right: 4px !important; text-align: center !important; }',
        'html:has(body.nd-create-students-page), body.nd-create-students-page { background: #f3f5fb !important; }',
        'body.nd-create-students-page > #searchForm, body.nd-create-students-page > .white-header-block { display: none !important; }',
        'body.nd-create-students-page > section.programs { width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 14px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-create-students-page > footer, body.nd-create-students-page > .footer, body.nd-create-students-page > .nd-footer-root { margin-top: 0 !important; margin-bottom: 0 !important; width: 100% !important; }',
        'body.nd-create-students-page h4.close.page-header { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
        'body.nd-create-students-page form label, body.nd-create-students-page form .control-label { font-size: 12.5px !important; line-height: 1.25 !important; margin-bottom: 4px !important; }',
        'body.nd-create-students-page form .checkbox label, body.nd-create-students-page form label:has(input[type="checkbox"]), body.nd-create-students-page form input[type="checkbox"] + label { font-size: 12px !important; line-height: 1.25 !important; font-weight: 400 !important; }',
        'html:has(body.nd-parent-cert-page), body.nd-parent-cert-page { background: #f3f5fb !important; }',
        'body.nd-parent-cert-page > #searchForm, body.nd-parent-cert-page > .white-header-block { display: none !important; }',
        'body.nd-parent-cert-page > section.programs { width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 14px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-parent-cert-page > footer, body.nd-parent-cert-page > .footer, body.nd-parent-cert-page > .nd-footer-root { margin-top: 0 !important; margin-bottom: 0 !important; width: 100% !important; }',
        'body.nd-parent-cert-page ul.list-group { display: block !important; width: 100% !important; margin: 4px 0 0 0 !important; padding: 0 !important; background: transparent !important; }',
        'body.nd-parent-cert-page ul.list-group > li.list-group-item { display: block !important; width: 100% !important; background: #ffffff !important; border: 1px solid #dbe4ee !important; border-radius: 16px !important; padding: 14px 12px !important; margin: 0 0 12px 0 !important; box-shadow: 0 2px 6px rgba(15, 23, 42, 0.05) !important; overflow: hidden !important; }',
        'body.nd-parent-cert-page li.list-group-item .row { display: block !important; margin: 0 !important; }',
        'body.nd-parent-cert-page li.list-group-item .col-md-6 { display: block !important; width: 100% !important; padding: 0 !important; float: none !important; text-align: center !important; }',
        'body.nd-parent-cert-page li.list-group-item .col-md-6:first-child { font-size: 15px !important; font-weight: 700 !important; color: #1e293b !important; margin-bottom: 4px !important; }',
        'body.nd-parent-cert-page li.list-group-item p { margin: 0 0 7px 0 !important; padding: 0 !important; }',
        'body.nd-parent-cert-page li.list-group-item p.text-success { margin-bottom: 10px !important; font-size: 13.5px !important; font-weight: 600 !important; }',
        'body.nd-parent-cert-page li.list-group-item a.btn.standart-button { display: flex !important; align-items: center !important; justify-content: center !important; width: 100% !important; min-height: 38px !important; height: auto !important; padding: 8px 12px !important; margin: 0 !important; background: #eef4fc !important; border: 1px solid #bfd3ee !important; border-radius: 10px !important; color: #1e3a8a !important; font-size: 13px !important; font-weight: 600 !important; line-height: 1.25 !important; white-space: normal !important; text-align: center !important; box-shadow: 0 1px 2px rgba(30, 58, 138, 0.06) !important; }',
        'body.nd-parent-cert-page li.list-group-item a.btn:not(.standart-button):not(.btn-default) { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; max-width: 100% !important; min-height: 36px !important; height: 36px !important; padding: 0 20px !important; margin: 6px auto 2px auto !important; font-size: 13px !important; font-weight: 600 !important; border-radius: 10px !important; }',
        'body.nd-parent-cert-page li.list-group-item a.blue-button { display: flex !important; float: none !important; position: static !important; align-items: center !important; justify-content: center !important; width: fit-content !important; max-width: 100% !important; min-height: 36px !important; height: 36px !important; padding: 0 22px !important; margin: 8px auto 2px auto !important; font-size: 13px !important; font-weight: 600 !important; border-radius: 10px !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table, body.nd-parent-cert-page li.list-group-item table.table tbody { display: block !important; width: 100% !important; max-width: 100% !important; margin: 8px 0 0 0 !important; overflow: visible !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table tr { display: flex !important; flex-wrap: wrap !important; align-items: center !important; justify-content: flex-start !important; gap: 4px 6px !important; width: 100% !important; padding: 8px 4px !important; border-top: 1px solid #e2e8f0 !important; box-sizing: border-box !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td { display: block !important; border: none !important; padding: 0 !important; margin: 0 !important; white-space: normal !important; word-break: break-word !important; overflow-wrap: break-word !important; line-height: 1.28 !important; font-size: 12.5px !important; background: transparent !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(1) { flex: 0 0 auto !important; font-weight: 600 !important; color: #475569 !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(2) { flex: 0 0 auto !important; font-weight: 600 !important; color: #334155 !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(3) { flex: 1 1 100% !important; color: #1e293b !important; font-size: 12.5px !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(4) { flex: 1 1 calc(100% - 52px) !important; font-size: 12px !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(4) span { white-space: normal !important; display: inline !important; line-height: 1.25 !important; }',
        'body.nd-parent-cert-page li.list-group-item table.table td:nth-child(5) { flex: 0 0 42px !important; margin-left: auto !important; text-align: right !important; }',
        'html:has(body.nd-parent-statement-page) { min-height: 100vh !important; height: auto !important; background: #f3f5fb !important; }',
        'body.nd-parent-statement-page { min-height: 100vh !important; min-height: 100dvh !important; display: flex !important; flex-direction: column !important; background: #f3f5fb !important; }',
        'body.nd-parent-statement-page > #searchForm, body.nd-parent-statement-page > .white-header-block { display: none !important; }',
        'body.nd-parent-statement-page > section.programs { flex: 1 0 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 14px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-parent-statement-page > footer, body.nd-parent-statement-page > .footer, body.nd-parent-statement-page > .nd-footer-root { margin-top: auto !important; flex-shrink: 0 !important; margin-bottom: 0 !important; width: 100% !important; }',
        'body.nd-parent-statement-page form legend { font-size: 13.5px !important; letter-spacing: -0.2px !important; font-weight: 700 !important; line-height: 1.25 !important; margin: 10px 0 6px 0 !important; padding-bottom: 4px !important; }',
        'body.nd-parent-statement-page .alert { margin-bottom: 14px !important; }',
        'html:has(body.nd-notify-index-page) { min-height: 100vh !important; height: auto !important; background: #f3f5fb !important; }',
        'body.nd-notify-index-page { min-height: 100vh !important; min-height: 100dvh !important; display: flex !important; flex-direction: column !important; background: #f3f5fb !important; }',
        'body.nd-notify-index-page > #searchForm, body.nd-notify-index-page > .white-header-block { display: none !important; }',
        'body.nd-notify-index-page > section.programs { flex: 1 0 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 16px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-notify-index-page > footer, body.nd-notify-index-page > .footer, body.nd-notify-index-page > .nd-footer-root { margin-top: auto !important; margin-bottom: 0 !important; flex-shrink: 0 !important; width: 100% !important; }',
        'body.nd-notify-index-page .nd-notify-btns-row { display: flex !important; align-items: center !important; justify-content: center !important; flex-wrap: wrap !important; gap: 8px !important; width: 100% !important; margin: 6px 0 12px 0 !important; }',
        'body.nd-notify-index-page .nd-notify-btns-row > a, body.nd-notify-index-page .nd-notify-btns-row > button { margin: 0 !important; float: none !important; position: static !important; }',
        'body.nd-notify-index-page .tab-pane .notify-link-list-box { margin-top: 12px !important; }',
        'body.nd-notify-index-page .notify-inform-block { display: flex !important; flex-direction: column !important; align-items: flex-start !important; gap: 6px !important; position: static !important; height: auto !important; min-height: 0 !important; padding-bottom: 4px !important; }',
        'body.nd-notify-index-page .notify-inform-block .notify-info { display: block !important; position: static !important; width: 100% !important; white-space: normal !important; line-height: 1.3 !important; }',
        'body.nd-notify-index-page .notify-inform-block .notify-tags, body.nd-notify-index-page .notify-inform-block .notify-tag-priority { position: static !important; top: auto !important; bottom: auto !important; left: auto !important; right: auto !important; transform: none !important; display: inline-flex !important; align-items: center !important; margin: 2px 0 0 0 !important; }',
        'html:has(body.nd-acc-favorites-page) { min-height: 100vh !important; height: auto !important; background: #f3f5fb !important; }',
        'body.nd-acc-favorites-page { min-height: 100vh !important; min-height: 100dvh !important; display: flex !important; flex-direction: column !important; background: #f3f5fb !important; }',
        'body.nd-acc-favorites-page > #searchForm, body.nd-acc-favorites-page > .white-header-block { display: none !important; }',
        'body.nd-acc-favorites-page > section.programs { flex: 1 0 auto !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 0 16px 0 !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-acc-favorites-page > section.programs > .container-max-width { padding: 8px 6px 12px 6px !important; margin: 0 !important; width: 100% !important; max-width: 100% !important; }',
        'body.nd-acc-favorites-page > footer, body.nd-acc-favorites-page > .footer, body.nd-acc-favorites-page > .nd-footer-root { margin-top: auto !important; margin-bottom: 0 !important; flex-shrink: 0 !important; width: 100% !important; }',
        'body.nd-acc-favorites-page .menu-logged-container { display: none !important; }',
        'body.nd-acc-favorites-page p.breadcrumbs, body.nd-acc-favorites-page p.breadcrumbs.nd-grid-3 { display: flex !important; flex-wrap: wrap !important; align-items: center !important; justify-content: flex-start !important; gap: 6px !important; width: 100% !important; min-height: 0 !important; height: auto !important; padding: 2px 2px 6px 2px !important; margin: 0 0 4px 0 !important; background: transparent !important; border: none !important; box-shadow: none !important; }',
        'body.nd-acc-favorites-page p.breadcrumbs > * { display: inline-flex !important; flex-direction: row !important; align-items: center !important; vertical-align: middle !important; width: auto !important; min-width: 0 !important; max-width: 100% !important; min-height: 0 !important; height: auto !important; padding: 0 !important; margin: 0 !important; background: transparent !important; border: none !important; border-radius: 0 !important; box-shadow: none !important; font-size: 12px !important; line-height: 1.25 !important; }',
        'body.nd-acc-favorites-page p.breadcrumbs img.right_arrow { display: none !important; }',
        'body.nd-acc-favorites-page p.breadcrumbs a:first-of-type::after { content: "›" !important; display: inline-block !important; margin-left: 6px !important; color: #64748b !important; font-size: 14px !important; line-height: 1 !important; }',
        'body.nd-acc-favorites-page p.breadcrumbs + br { display: none !important; }',
        'body.nd-acc-favorites-page h4.close.page-header, body.nd-acc-favorites-page .loading-list-box { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
        'html:has(body.nd-parent-orders-page), body.nd-parent-orders-page { background: #f3f5fb !important; }',
        'body.nd-parent-orders-page > #searchForm, body.nd-parent-orders-page > .white-header-block { display: none !important; }',
        'body.nd-parent-orders-page > section.programs { width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 14px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-parent-orders-page > footer, body.nd-parent-orders-page > .footer, body.nd-parent-orders-page > .nd-footer-root { margin-top: 0 !important; margin-bottom: 0 !important; width: 100% !important; }',
        'body.nd-parent-orders-page h4.nd-order-year-header { font-size: 17px !important; line-height: 1.25 !important; padding: 8px 12px !important; margin: 4px 0 12px 0 !important; border-radius: 10px !important; }',
        'body.nd-parent-orders-page .warning-div-block { margin: 8px 0 4px 0 !important; padding: 10px 12px !important; border-radius: 12px !important; background: #e8f2ff !important; border: 1px solid #93c5fd !important; overflow: hidden !important; }',
        'body.nd-parent-orders-page .warning-div-block p.warning-info { font-size: 12.5px !important; line-height: 1.3 !important; margin: 0 !important; color: #1e40af !important; }',
        'body.nd-parent-orders-page #page_filter_form + br, body.nd-parent-orders-page .warning-div-block + br { display: none !important; }',
        'body.nd-parent-orders-page #page_filter_form { display: block !important; width: 100% !important; max-width: 100% !important; }',
        'body.nd-parent-orders-page #page_filter_form .btn-group { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 6px !important; width: 100% !important; max-width: 100% !important; min-width: 100% !important; margin: 8px 0 12px 0 !important; box-sizing: border-box !important; }',
        'body.nd-parent-orders-page #page_filter_form .btn-group > label { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 34px !important; min-height: 34px !important; max-height: 34px !important; padding: 0 4px !important; margin: 0 !important; float: none !important; border-radius: 8px !important; font-size: 10.5px !important; line-height: 1.15 !important; padding: 0 2px !important; white-space: nowrap !important; text-align: center !important; box-sizing: border-box !important; }',
        'body.nd-parent-orders-page #page_filter_form .btn-group > label[for="order_status_null"] { grid-column: 1 / -1 !important; font-size: 13px !important; }',
        'html:has(body.nd-materials-search-page), body.nd-materials-search-page { background: #f3f5fb !important; }',
        'body.nd-materials-search-page > #searchForm, body.nd-materials-search-page > .white-header-block { display: none !important; }',
        'body.nd-materials-search-page > section.programs { width: 100% !important; max-width: 100% !important; margin: 0 !important; padding-bottom: 10px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-materials-search-page > section.programs > .container-max-width { padding-bottom: 6px !important; margin-bottom: 0 !important; }',
        'body.nd-materials-search-page ul.elems_pagination { display: flex !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: center !important; gap: 3px !important; width: 100% !important; max-width: 100% !important; margin: 6px 0 4px 0 !important; padding: 0 !important; list-style: none !important; }',
        'body.nd-materials-search-page ul.elems_pagination > li { float: none !important; margin: 0 !important; padding: 0 !important; flex: 0 1 auto !important; min-width: 0 !important; }',
        'body.nd-materials-search-page ul.elems_pagination > li.nd-pag-hide { display: none !important; }',
        'body.nd-materials-search-page ul.elems_pagination > li > a, body.nd-materials-search-page ul.elems_pagination > li > span { display: inline-flex !important; align-items: center !important; justify-content: center !important; float: none !important; min-width: 26px !important; height: 28px !important; padding: 0 6px !important; margin: 0 !important; font-size: 11.5px !important; line-height: 1 !important; border-radius: 6px !important; }',
        'body.nd-materials-search-page > footer, body.nd-materials-search-page > .footer, body.nd-materials-search-page > .nd-footer-root { margin-top: 0 !important; margin-bottom: 0 !important; width: 100% !important; }',
        'body.nd-materials-search-page .filter_el label, body.nd-materials-search-page form label { font-size: 12.5px !important; line-height: 1.25 !important; margin-bottom: 4px !important; }',
        'body.nd-materials-search-page .filter_el input[type="text"], body.nd-materials-search-page .filter_el input[type="number"], body.nd-materials-search-page .filter_el input.form-control { height: 36px !important; min-height: 36px !important; max-height: 36px !important; padding: 6px 10px !important; font-size: 13px !important; line-height: 1.2 !important; border-radius: 6px !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page .checkbox label, body.nd-materials-search-page label:has(input[type="checkbox"]), body.nd-materials-search-page input[type="checkbox"] + label { font-size: 12px !important; line-height: 1.25 !important; font-weight: 400 !important; }',
        'body.nd-materials-search-page .bootstrap-select.open > .dropdown-menu, body.nd-materials-search-page .bootstrap-select.open > .dropdown-menu.nd-hidden-dirs { display: block !important; visibility: visible !important; opacity: 1 !important; width: 100% !important; min-width: 100% !important; max-width: 100% !important; left: 0 !important; right: 0 !important; box-sizing: border-box !important; padding: 4px 0 !important; }',
        'body.nd-materials-search-page .bootstrap-select .dropdown-menu.inner { width: 100% !important; min-width: 100% !important; max-width: 100% !important; overflow-x: hidden !important; }',
        'body.nd-materials-search-page .bootstrap-select .dropdown-menu ul.inner { padding: 2px 0 !important; margin: 0 !important; }',
        'body.nd-materials-search-page .bootstrap-select .dropdown-menu li { margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; }',
        'body.nd-materials-search-page .bootstrap-select .dropdown-menu li a { display: flex !important; align-items: center !important; justify-content: space-between !important; padding: 4px 10px !important; margin: 0 !important; min-height: 0 !important; height: auto !important; font-size: 12px !important; line-height: 1.2 !important; white-space: normal !important; word-break: break-word !important; }',
        'body.nd-materials-search-page .bootstrap-select .dropdown-menu li a span { margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; font-size: 12px !important; line-height: 1.2 !important; white-space: normal !important; word-break: break-word !important; }',
        'body.nd-materials-search-page a.white-button[name="filter_reset"], body.nd-materials-search-page button[name="filter_submit"] { display: flex !important; align-items: center !important; justify-content: center !important; text-align: center !important; width: 100% !important; max-width: 100% !important; height: 40px !important; min-height: 40px !important; max-height: 40px !important; padding: 0 14px !important; margin: 0 0 8px 0 !important; font-size: 13.5px !important; font-weight: 400 !important; line-height: 1.2 !important; border-radius: 10px !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page a.white-button[name="filter_reset"] { background: #fef08a !important; border: 1px solid #eab308 !important; color: #713f12 !important; }',
        'body.nd-materials-search-page button[name="filter_submit"] { background: #e0f2fe !important; border: 1px solid #7dd3fc !important; color: #0369a1 !important; }',
        'body.nd-materials-search-page .but.sort-materials-list { display: flex !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: space-between !important; gap: 6px !important; width: 100% !important; float: none !important; margin: 12px 0 10px 0 !important; }',
        'body.nd-materials-search-page .but.sort-materials-list > button { display: inline-flex !important; align-items: center !important; justify-content: center !important; text-align: center !important; flex: 1 1 0 !important; width: 0 !important; min-width: 0 !important; height: 38px !important; min-height: 38px !important; max-height: 38px !important; margin: 0 !important; padding: 2px 4px !important; font-size: 11px !important; line-height: 1.15 !important; white-space: normal !important; border-radius: 8px !important; }',
        'body.nd-materials-search-page .pull-right.sort-materials-list:not(.but) { float: none !important; display: block !important; margin: 0 0 12px 0 !important; }',
        'body.nd-materials-search-page .block_el { padding: 12px !important; border-radius: 14px !important; }',
        'body.nd-materials-search-page .block_el { position: relative !important; padding: 12px !important; border-radius: 14px !important; }',
        'body.nd-materials-search-page .block_el .favorites { position: absolute !important; top: 10px !important; right: 10px !important; display: flex !important; align-items: center !important; justify-content: center !important; width: 36px !important; height: 36px !important; margin: 0 !important; padding: 0 !important; z-index: 2 !important; visibility: visible !important; opacity: 1 !important; }',
        'body.nd-materials-search-page .block_el .favorites img { display: block !important; visibility: visible !important; opacity: 1 !important; width: 28px !important; height: 28px !important; max-width: 28px !important; max-height: 28px !important; object-fit: contain !important; }',
        'body.nd-materials-search-page .block_el .card-images-and-insignias { width: 84px !important; height: 84px !important; min-width: 84px !important; min-height: 84px !important; max-width: 84px !important; max-height: 84px !important; border-radius: 50% !important; border: 2px solid #e2e8f0 !important; box-shadow: 0 3px 10px rgba(15, 23, 42, 0.12) !important; background: #ffffff !important; overflow: hidden !important; margin: 0 0 6px 0 !important; padding: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; }',
        'body.nd-materials-search-page .block_el .card-images-and-insignias img { width: 100% !important; height: 100% !important; max-width: 100% !important; max-height: 100% !important; object-fit: cover !important; border-radius: 50% !important; margin: 0 !important; }',
        'body.nd-materials-search-page .block_el br { display: none !important; }',
        'body.nd-materials-search-page .block_el a[href*="/materials/program/"] { display: block !important; clear: both !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; padding: 0 !important; margin: 2px 0 4px 0 !important; text-align: left !important; float: none !important; }',
        'body.nd-materials-search-page .block_el a[href*="/materials/program/"] h4 { display: block !important; width: 100% !important; max-width: 100% !important; font-size: 14.5px !important; line-height: 1.25 !important; margin: 0 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; text-align: left !important; }',
        'body.nd-materials-search-page .block_el > div { margin: 0 !important; padding: 0 !important; }',
        'body.nd-materials-search-page .block_el > div > p { font-size: 12px !important; line-height: 1.24 !important; margin: 0 0 4px 0 !important; padding: 0 !important; }',
        'body.nd-materials-search-page .block_el > div > p:last-child { margin-bottom: 0 !important; }',
        'body.nd-materials-search-page .block_el .types { display: flex !important; flex-wrap: wrap !important; align-items: center !important; gap: 5px !important; margin: 5px 0 !important; padding: 0 !important; min-height: 0 !important; }',
        'body.nd-materials-search-page .block_el .types .type { display: inline-flex !important; align-items: center !important; justify-content: center !important; min-height: 0 !important; height: auto !important; padding: 5px 10px !important; margin: 0 !important; border-radius: 8px !important; font-size: 13px !important; line-height: 1.2 !important; white-space: normal !important; text-align: center !important; }',
        'body.nd-materials-search-page .block_el .types .type.blue { font-size: 12.5px !important; }',
        'body.nd-materials-search-page .block_el a.with_underline { display: block !important; width: 100% !important; font-size: 11px !important; line-height: 1.22 !important; margin: 5px 0 0 0 !important; padding: 0 !important; min-height: 0 !important; }',
        'body.nd-materials-search-page #nd-materials-filter-open-btn { display: flex !important; align-items: center !important; justify-content: center !important; gap: 8px !important; width: 100% !important; height: 42px !important; min-height: 42px !important; margin: 4px 0 8px 0 !important; padding: 0 16px !important; background: #ffffff !important; border: 1.5px solid #3b82f6 !important; border-radius: 12px !important; color: #1d4ed8 !important; font-size: 14px !important; font-weight: 600 !important; box-shadow: 0 2px 6px rgba(59, 130, 246, 0.12) !important; cursor: pointer !important; }',
        'body.nd-materials-search-page #nd-materials-filter-open-btn .nd-flt-badge { display: inline-flex !important; align-items: center !important; justify-content: center !important; min-width: 20px !important; height: 20px !important; padding: 0 6px !important; border-radius: 999px !important; background: #2563eb !important; color: #ffffff !important; font-size: 11px !important; font-weight: 700 !important; }',
        'body.nd-materials-search-page:not(.nd-materials-filter-modal-open) .sch-info > .container_info { display: none !important; }',
        'body.nd-materials-search-page.nd-materials-filter-modal-open { overflow: hidden !important; }',
        'body.nd-materials-search-page.nd-materials-filter-modal-open .sch-info > .container_info { display: flex !important; align-items: flex-start !important; justify-content: center !important; position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100vh !important; height: 100dvh !important; z-index: 1050 !important; background: rgba(15, 23, 42, 0.55) !important; padding: 12px 10px 24px 10px !important; margin: 0 !important; overflow-y: auto !important; -webkit-overflow-scrolling: touch !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page.nd-materials-filter-modal-open .sch-info > .container_info > form.filters.search-form { display: block !important; position: relative !important; width: 100% !important; max-width: 480px !important; background: #ffffff !important; border-radius: 16px !important; padding: 14px 12px !important; margin: 4px auto 20px auto !important; box-shadow: 0 12px 32px rgba(15, 23, 42, 0.25) !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page .nd-flt-modal-head { display: flex !important; align-items: center !important; justify-content: space-between !important; margin: 0 0 10px 0 !important; padding: 0 0 8px 0 !important; border-bottom: 1px solid #e2e8f0 !important; }',
        'body.nd-materials-search-page .nd-flt-modal-title { font-size: 16px !important; font-weight: 700 !important; color: #0f172a !important; margin: 0 !important; }',
        'body.nd-materials-search-page .nd-flt-modal-close { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 32px !important; height: 32px !important; min-width: 32px !important; min-height: 32px !important; padding: 0 !important; margin: 0 !important; border-radius: 8px !important; background: #f1f5f9 !important; border: 1px solid #cbd5e1 !important; color: #334155 !important; font-size: 20px !important; line-height: 1 !important; cursor: pointer !important; }',
        'body.nd-materials-search-page .search-org-name-helper { position: relative !important; width: 100% !important; max-width: 100% !important; margin: 5px 0 2px 0 !important; padding: 0 !important; background: #ffffff !important; border: 1px solid #cbd5e1 !important; border-radius: 12px !important; box-shadow: 0 8px 20px rgba(15, 23, 42, 0.14) !important; overflow: hidden !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page .search-org-name-helper > ul.panel { position: relative !important; margin: 0 !important; padding: 9px 11px !important; background: transparent !important; border: none !important; border-radius: 12px !important; box-shadow: none !important; max-height: 210px !important; overflow-y: auto !important; box-sizing: border-box !important; }',
        'body.nd-materials-search-page .search-org-name-helper h5 { font-size: 12px !important; font-weight: 700 !important; line-height: 1.25 !important; color: #334155 !important; margin: 0 0 6px 0 !important; padding: 0 26px 0 0 !important; white-space: nowrap !important; overflow: hidden !important; text-overflow: ellipsis !important; }',
        'body.nd-materials-search-page .search-org-name-helper li.search-result-helper-element { margin: 0 0 4px 0 !important; padding: 0 !important; list-style: none !important; border-radius: 8px !important; }',
        'body.nd-materials-search-page .search-org-name-helper li.search-result-helper-element:last-child { margin-bottom: 0 !important; }',
        'body.nd-materials-search-page .search-org-name-helper li.search-result-helper-element p, body.nd-materials-search-page .search-org-name-helper .sch_guid-search-elem { display: block !important; margin: 0 !important; padding: 6px 8px !important; font-size: 13px !important; font-weight: 400 !important; line-height: 1.32 !important; color: #0284c7 !important; background: #f8fafc !important; border-radius: 8px !important; white-space: normal !important; word-break: break-word !important; cursor: pointer !important; }',
        'body.nd-materials-search-page .nd-org-helper-close { position: absolute !important; top: 6px !important; right: 7px !important; z-index: 5 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 24px !important; height: 24px !important; padding: 0 !important; margin: 0 !important; border-radius: 6px !important; background: #f1f5f9 !important; border: 1px solid #cbd5e1 !important; color: #475569 !important; font-size: 16px !important; line-height: 1 !important; cursor: pointer !important; }',
        'html:has(body.nd-material-program-page), body.nd-material-program-page { background: #f3f5fb !important; }',
        'body.nd-material-program-page > #searchForm, body.nd-material-program-page > .white-header-block { display: none !important; }',
        'body.nd-material-program-page > section.search_card { width: 100% !important; margin: 0 !important; padding-top: 8px !important; padding-bottom: 14px !important; background: #f3f5fb !important; border: none !important; }',
        'body.nd-material-program-page > section.search_card > .container-max-width { padding-top: 0 !important; margin-top: 0 !important; }',
        'body.nd-material-program-page #nd-materials-filter-open-btn { display: flex !important; align-items: center !important; justify-content: center !important; gap: 8px !important; width: 100% !important; height: 40px !important; margin: 0 0 6px 0 !important; padding: 0 16px !important; background: #ffffff !important; border: 1.5px solid #3b82f6 !important; border-radius: 12px !important; color: #1d4ed8 !important; font-size: 14px !important; font-weight: 600 !important; }',
        'body.nd-material-program-page #nd-materials-filter-open-btn .nd-flt-badge { display: inline-flex !important; align-items: center !important; justify-content: center !important; min-width: 20px !important; height: 20px !important; padding: 0 6px !important; border-radius: 999px !important; background: #2563eb !important; color: #ffffff !important; font-size: 11px !important; font-weight: 700 !important; }',
        'body.nd-material-program-page:not(.nd-materials-filter-modal-open) .sch-info > .container_info { display: none !important; }',
        'body.nd-material-program-page.nd-materials-filter-modal-open { overflow: hidden !important; }',
        'body.nd-material-program-page.nd-materials-filter-modal-open .sch-info > .container_info { display: flex !important; align-items: flex-start !important; justify-content: center !important; position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100dvh !important; z-index: 1050 !important; background: rgba(15, 23, 42, 0.55) !important; padding: 12px 10px 24px 10px !important; margin: 0 !important; overflow-y: auto !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page.nd-materials-filter-modal-open .sch-info > .container_info > form.filters.search-form { display: block !important; position: relative !important; width: 100% !important; max-width: 480px !important; background: #ffffff !important; border-radius: 16px !important; padding: 14px 12px !important; margin: 4px auto 20px auto !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page .nd-flt-modal-head { display: flex !important; align-items: center !important; justify-content: space-between !important; margin: 0 0 10px 0 !important; padding: 0 0 8px 0 !important; border-bottom: 1px solid #e2e8f0 !important; }',
        'body.nd-material-program-page .nd-flt-modal-title { font-size: 16px !important; font-weight: 700 !important; color: #0f172a !important; margin: 0 !important; }',
        'body.nd-material-program-page .nd-flt-modal-close { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 32px !important; height: 32px !important; padding: 0 !important; margin: 0 !important; border-radius: 8px !important; background: #f1f5f9 !important; border: 1px solid #cbd5e1 !important; color: #334155 !important; font-size: 20px !important; line-height: 1 !important; }',
        'body.nd-material-program-page .event_main_head { display: flex !important; flex-direction: column !important; align-items: stretch !important; width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 0 10px 0 !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page .event_main_head > .favorites { order: 1 !important; align-self: flex-end !important; position: static !important; float: none !important; margin: -2px 0 4px 0 !important; padding: 0 !important; }',
        'body.nd-material-program-page .event_main_head > .favorites button.add-favorites { display: inline-flex !important; align-items: center !important; justify-content: center !important; padding: 5px 10px !important; min-height: 30px !important; border-radius: 8px !important; }',
        'body.nd-material-program-page .event_main_head > .favorites button.add-favorites p { font-size: 12px !important; line-height: 1.2 !important; margin: 0 !important; display: inline-flex !important; align-items: center !important; gap: 5px !important; }',
        'body.nd-material-program-page .event_main_head > .favorites button.add-favorites img { width: 14px !important; height: 14px !important; }',
        'body.nd-material-program-page .event_main_head > h4 { order: 2 !important; display: block !important; clear: both !important; float: none !important; width: 100% !important; max-width: 100% !important; margin: 0 0 8px 0 !important; padding: 0 !important; font-size: 15.5px !important; line-height: 1.24 !important; text-align: left !important; }',
        'body.nd-material-program-page .event_main_head > .types { order: 3 !important; display: flex !important; flex-wrap: wrap !important; align-items: center !important; gap: 5px !important; margin: 0 !important; padding: 0 !important; }',
        'body.nd-material-program-page .event_main_head > .types .type { display: inline-flex !important; align-items: center !important; justify-content: center !important; height: auto !important; padding: 4px 9px !important; margin: 0 !important; border-radius: 8px !important; font-size: 12.5px !important; line-height: 1.2 !important; white-space: normal !important; }',
        'body.nd-material-program-page .block:has(> .block_head) { margin: 0 0 8px 0 !important; padding: 0 !important; border-radius: 12px !important; overflow: hidden !important; background: #ffffff !important; border: 1px solid #e2e8f0 !important; }',
        'body.nd-material-program-page .block > .block_head { display: flex !important; align-items: center !important; justify-content: space-between !important; position: relative !important; width: 100% !important; min-height: 40px !important; padding: 9px 38px 9px 14px !important; margin: 0 !important; background: #ffffff !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page .block > .block_head h6 { margin: 0 !important; padding: 0 !important; font-size: 13.5px !important; font-weight: 600 !important; line-height: 1.25 !important; text-align: left !important; float: none !important; width: auto !important; }',
        'body.nd-material-program-page .block > .block_head img { position: absolute !important; right: 14px !important; top: 50% !important; transform: translateY(-50%) !important; margin: 0 !important; float: none !important; width: 12px !important; height: 12px !important; }',
        'body.nd-material-program-page .block > .block_body { padding: 10px 14px 12px 14px !important; margin: 0 !important; border-top: 1px solid #eef2f6 !important; }',
        'body.nd-material-program-page .block > .block_body p:empty { display: none !important; }',
        'body.nd-material-program-page .block > .block_body .block__body-cover, body.nd-material-program-page .block > .block_body .description-program, body.nd-material-program-page .block > .block_body .desc, body.nd-material-program-page .block > .block_body .desc .text { height: auto !important; min-height: 0 !important; max-height: none !important; }',
        'body.nd-material-program-page .block > .block_body .desc:has(> p.text:empty) { display: none !important; }',
        'body.nd-material-program-page .block > .block_body .desc, body.nd-material-program-page .block > .block_body .desc p, body.nd-material-program-page .block > .block_body .field, body.nd-material-program-page .block > .block_body .text, body.nd-material-program-page .block > .block_body p, body.nd-material-program-page .block > .block_body li, body.nd-material-program-page .block > .block_body a { display: block !important; width: 100% !important; max-width: 100% !important; white-space: normal !important; text-overflow: clip !important; overflow: visible !important; word-break: break-word !important; overflow-wrap: anywhere !important; font-size: 12.5px !important; line-height: 1.35 !important; }',
        'body.nd-material-program-page .block > .block_body h3, body.nd-material-program-page .block > .block_body h4 { font-size: 13.5px !important; font-weight: 700 !important; line-height: 1.3 !important; }',
        'body.nd-material-program-page .block > .block_body h3, body.nd-material-program-page .block > .block_body h4 { font-size: 13.5px !important; font-weight: 700 !important; }',
        'body.nd-material-program-page .block__body-cover, body.nd-material-program-page .block__body-cover img, body.nd-material-program-page .card-images-and-insignias { border-radius: 16px !important; overflow: hidden !important; }',
        'body.nd-material-program-page .block.show-all-time .block_body * { font-size: 12px !important; line-height: 1.3 !important; }',
        'body.nd-material-program-page .block.show-all-time .block_body h3 { font-size: 13px !important; font-weight: 700 !important; line-height: 1.28 !important; margin: 0 0 6px 0 !important; }',
        'html body.nd-material-program-page .block.show-all-time > .block_body { padding: 12px 14px 14px 14px !important; margin: 0 !important; box-sizing: border-box !important; }',
        'html body.nd-material-program-page .block.show-all-time .row { margin-left: 0 !important; margin-right: 0 !important; }',
        'html body.nd-material-program-page .block.show-all-time > .block_body .description-program, html body.nd-material-program-page .block.show-all-time > .block_body [class*="col-"] { width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; float: none !important; }',
        'body.nd-material-program-page .block.show-all-time button.add-order-parent-child { display: inline-flex !important; align-items: center !important; justify-content: center !important; gap: 7px !important; width: auto !important; min-width: 170px !important; height: 40px !important; min-height: 40px !important; max-height: 40px !important; padding: 0 20px !important; margin: 8px 0 12px 4px !important; border-radius: 11px !important; font-size: 13.5px !important; font-weight: 600 !important; line-height: 1 !important; }',
        'body.nd-material-program-page .block.show-all-time button.add-order-parent-child p, body.nd-material-program-page .block.show-all-time button.add-order-parent-child span { display: inline-flex !important; align-items: center !important; margin: 0 !important; padding: 0 !important; line-height: 1 !important; }',
        'body.nd-material-program-page .block.show-all-time .calendar-month { display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; width: 100% !important; max-width: 100% !important; margin: 8px auto !important; padding: 0 !important; }',
        'body.nd-material-program-page .block.show-all-time .calendar-month > div { display: flex !important; flex-direction: column !important; align-items: center !important; width: 100% !important; }',
        'html body.nd-material-program-page .block.show-all-time .datepicker, html body.nd-material-program-page .block.show-all-time .datepicker-inline, html body.nd-material-program-page .block.show-all-time .datepicker-days { display: block !important; width: 100% !important; max-width: 100% !important; margin: 6px auto !important; padding: 0 !important; float: none !important; }',
        'html body.nd-material-program-page .block.show-all-time > .block_body table { display: table !important; width: 100% !important; min-width: 0 !important; max-width: 280px !important; margin: 6px auto !important; table-layout: fixed !important; border-collapse: collapse !important; float: none !important; }',
        'body.nd-material-program-page .block.show-all-time .block_body .calendar-month, body.nd-material-program-page .block.show-all-time .block_body .shedule_info { display: block !important; width: 100% !important; max-width: 100% !important; margin: 4px auto !important; text-align: center !important; float: none !important; }',
        'body.nd-material-program-page .block.show-all-time .shedule_info { display: block !important; width: 100% !important; text-align: center !important; margin: 2px auto 0 auto !important; }',
        'body.nd-material-program-page .block.show-all-time.nd-grp-collapsed > .block_body { display: none !important; }',
        'body.nd-material-program-page .block.show-all-time.nd-grp-collapsed > .block_head img { transform: translateY(-50%) rotate(180deg) !important; }',
        'body.nd-material-program-page .block.show-all-time .block_body table th, body.nd-material-program-page .block.show-all-time .block_body table td { width: 14.28% !important; min-width: 0 !important; max-width: none !important; white-space: nowrap !important; word-break: normal !important; overflow-wrap: normal !important; text-align: center !important; padding: 5px 0 !important; font-size: 11.5px !important; }',
        'html body.nd-material-program-page .block_info_header { display: block !important; clear: both !important; position: relative !important; z-index: 2 !important; height: auto !important; min-height: 0 !important; max-height: none !important; overflow: visible !important; margin: 16px 0 14px 0 !important; padding: 0 !important; transform: none !important; }',
        'html body.nd-material-program-page .block_info_header h2.nd-page-title-fit { display: block !important; position: static !important; transform: none !important; font-size: 14.5px !important; line-height: 1.35 !important; padding: 0 !important; margin: 0 !important; height: auto !important; max-height: none !important; overflow: visible !important; white-space: normal !important; }',
        'body.nd-material-program-page #nd-reviews-open-btn { display: flex !important; align-items: center !important; justify-content: center !important; gap: 8px !important; width: 100% !important; height: 42px !important; margin: 10px 0 6px 0 !important; padding: 0 16px !important; background: #fef08a !important; border: 1.5px solid #eab308 !important; border-radius: 12px !important; color: #713f12 !important; font-size: 14px !important; font-weight: 600 !important; box-shadow: 0 2px 6px rgba(234, 179, 8, 0.16) !important; cursor: pointer !important; }',
        'body.nd-material-program-page #nd-reviews-modal { display: none !important; }',
        'body.nd-material-program-page.nd-reviews-modal-open { overflow: hidden !important; }',
        'body.nd-material-program-page.nd-reviews-modal-open #nd-reviews-modal { display: flex !important; align-items: flex-start !important; justify-content: center !important; position: fixed !important; inset: 0 !important; width: 100vw !important; height: 100dvh !important; z-index: 1055 !important; background: rgba(15, 23, 42, 0.55) !important; padding: 14px 10px 24px 10px !important; overflow-y: auto !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page #nd-reviews-modal .nd-rev-dialog { width: 100% !important; max-width: 480px !important; background: #ffffff !important; border-radius: 16px !important; padding: 14px 12px !important; margin: 6px auto 20px auto !important; box-shadow: 0 12px 32px rgba(15, 23, 42, 0.25) !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page #nd-reviews-modal .panel { border: none !important; box-shadow: none !important; margin: 0 0 10px 0 !important; }',
        'body.nd-material-program-page #nd-reviews-modal .panel-body { padding: 0 !important; }',
        'body.nd-material-program-page .calendar-month table.table { width: 100% !important; min-width: 0 !important; max-width: 100% !important; margin: 0 0 8px 0 !important; table-layout: fixed !important; border-collapse: collapse !important; }',
        'body.nd-material-program-page .calendar-month table.table th, body.nd-material-program-page .calendar-month table.table td { width: 14.28% !important; min-width: 0 !important; max-width: none !important; white-space: nowrap !important; word-break: normal !important; overflow-wrap: normal !important; text-align: center !important; padding: 5px 0 !important; font-size: 11.5px !important; }',
        'body.nd-material-program-page .calendar-month .shedule_info { display: block !important; width: 100% !important; text-align: center !important; font-size: 12px !important; line-height: 1.35 !important; }',
        'body.nd-material-program-page #program_plan + .block_body .icon-type { display: flex !important; align-items: center !important; gap: 10px !important; }',
        'body.nd-material-program-page #program_plan + .block_body .icon-type i.icon { font-size: 28px !important; color: #2563eb !important; }',
        'body.nd-material-program-page #program_plan + .block_body a.docs-link { display: inline-flex !important; align-items: center !important; justify-content: center !important; height: 34px !important; padding: 0 14px !important; border-radius: 8px !important; background: #eff6ff !important; border: 1px solid #93c5fd !important; color: #1d4ed8 !important; font-weight: 600 !important; }',
        'body.nd-material-program-page textarea#TEXT { border-radius: 12px !important; padding: 10px 12px !important; font-size: 13px !important; }',
        '.nd-org-suggest-box { position: relative !important; top: 0 !important; left: 0 !important; right: 0 !important; transform: none !important; margin-top: 4px !important; margin-bottom: 8px !important; width: 100% !important; max-width: 100% !important; height: auto !important; min-height: 0 !important; max-height: none !important; overflow: visible !important; padding: 8px 10px !important; z-index: 50 !important; }',
        '.nd-org-suggest-box * { height: auto !important; max-height: none !important; line-height: 1.28 !important; white-space: normal !important; }',
        'table.dataTable, .dataTables_wrapper table { width: 100% !important; max-width: 100% !important; table-layout: auto !important; }',
        'table.dataTable th, table.dataTable td, .dataTables_wrapper table th, .dataTables_wrapper table td { padding: 6px 4px !important; font-size: 12px !important; vertical-align: middle !important; }',
        '.dataTables_wrapper { width: 100% !important; max-width: 100% !important; overflow-x: hidden !important; padding: 0 !important; }',
        '.dataTables_wrapper .row { margin-left: 0 !important; margin-right: 0 !important; }',
        '.dataTables_wrapper [class*="col-"] { padding-left: 0 !important; padding-right: 0 !important; }',
        'table.dataTable thead th { background-image: none !important; padding-right: 2px !important; line-height: 1.15 !important; }',
        'table.dataTable thead th::before, table.dataTable thead th::after { display: none !important; content: none !important; }',
        '.table-responsive, .dataTables_scroll, .dataTables_scrollHead, .dataTables_scrollBody { width: 100% !important; max-width: 100% !important; overflow-x: hidden !important; margin: 0 !important; padding: 0 !important; border: none !important; }',
        'table.dataTable { width: calc(100% - 2px) !important; max-width: calc(100% - 2px) !important; margin: 0 !important; border-collapse: collapse !important; }',
        'table.dataTable th:first-child { width: 62px !important; max-width: 62px !important; white-space: normal !important; font-size: 10px !important; padding-left: 2px !important; padding-right: 3px !important; }',
        'table.dataTable td:first-child { width: 62px !important; max-width: 62px !important; white-space: nowrap !important; font-size: 10.5px !important; padding-left: 2px !important; padding-right: 3px !important; }',
        'table.dataTable th:nth-child(2), table.dataTable td:nth-child(2) { width: auto !important; min-width: 0 !important; word-break: normal !important; overflow-wrap: break-word !important; hyphens: none !important; padding-left: 3px !important; padding-right: 3px !important; }',
        'table.dataTable th:last-child, table.dataTable td:last-child { width: 48px !important; min-width: 48px !important; max-width: 48px !important; white-space: nowrap !important; text-align: center !important; padding-left: 0 !important; padding-right: 2px !important; font-size: 9.5px !important; }',
        'body.nd-teacher-programs-page #ajax_dt_wrapper, body.nd-teacher-programs-page .dataTables_wrapper, body.nd-teacher-programs-page .nd-tp-unclip { overflow: visible !important; overflow-x: visible !important; }',
        'body.nd-teacher-programs-page .nd-teacher-dt-scroll, body.nd-teacher-programs-page .table-responsive, body.nd-teacher-programs-page .dataTables_scrollBody { display: block !important; width: calc(100vw - 12px) !important; max-width: calc(100vw - 12px) !important; margin-left: calc(50% - 50vw + 6px) !important; margin-right: calc(50% - 50vw + 6px) !important; padding: 0 !important; overflow-x: auto !important; overflow-y: visible !important; -webkit-overflow-scrolling: touch !important; touch-action: pan-x pan-y !important; border: none !important; border-top: 1px solid #e2e8f0 !important; border-bottom: 1px solid #e2e8f0 !important; border-radius: 0 !important; background: #fff !important; box-sizing: border-box !important; }',
        'body.nd-teacher-programs-page #ajax_dt, body.nd-teacher-programs-page table.dataTable { width: max-content !important; min-width: 100% !important; max-width: none !important; table-layout: auto !important; margin: 0 !important; border-radius: 0 !important; border-collapse: collapse !important; }',
        'body.nd-teacher-programs-page #ajax_dt th, body.nd-teacher-programs-page #ajax_dt td { width: auto !important; min-width: 88px !important; max-width: 240px !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; padding: 8px 8px !important; font-size: 12px !important; text-align: left !important; vertical-align: middle !important; }',
        'body.nd-teacher-programs-page #ajax_dt th:nth-child(3), body.nd-teacher-programs-page #ajax_dt td:nth-child(3) { min-width: 72px !important; text-align: center !important; }',
        'body.nd-teacher-programs-page #ajax_dt th:nth-child(4), body.nd-teacher-programs-page #ajax_dt td:nth-child(4), body.nd-teacher-programs-page #ajax_dt th:nth-child(5), body.nd-teacher-programs-page #ajax_dt td:nth-child(5) { min-width: 185px !important; max-width: 260px !important; }',
        'body.nd-teacher-programs-page #ajax_dt th:last-child, body.nd-teacher-programs-page #ajax_dt td:last-child { min-width: 84px !important; max-width: none !important; text-align: center !important; white-space: nowrap !important; }',
        'body.nd-teacher-programs-page .dataTables_info { display: block !important; margin-top: 10px !important; padding-top: 4px !important; clear: both !important; text-align: center !important; font-size: 12px !important; }',
        'body.nd-teacher-programs-page, body.nd-teacher-programs-page main, body.nd-teacher-programs-page .nd-tp-unclip { background-color: #e6edf7 !important; margin-bottom: 0 !important; padding-bottom: 0 !important; }',
        'body.nd-teacher-programs-page .dataTables_paginate { margin-bottom: 0 !important; padding-bottom: 12px !important; }',
        'body.nd-teacher-programs-page footer, body.nd-teacher-programs-page .footer, body.nd-teacher-programs-page .nd-footer-root { margin-top: 0 !important; }',
        'table.dataTable td:last-child a, table.dataTable td:last-child button, table.dataTable td:last-child .btn { width: 32px !important; min-width: 32px !important; height: 32px !important; padding: 0 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; margin: 0 auto !important; }',
        'html body.nd-material-program-page .blocks.cards { display: flex !important; flex-direction: column !important; gap: 10px !important; position: relative !important; top: 0 !important; left: 0 !important; transform: none !important; clear: both !important; width: 100% !important; margin: 0 !important; padding: 0 !important; } html body.nd-material-program-page .blocks.cards .block_inline, html body.nd-material-program-page .blocks.cards .block_el { position: static !important; top: auto !important; left: auto !important; transform: none !important; margin-top: 0 !important; } html body.nd-material-program-page #childrenForm { padding: 10px !important; } html body.nd-material-program-page #childrenForm .modal-dialog { width: 100% !important; max-width: 420px !important; margin: 12px auto !important; } html body.nd-material-program-page #childrenForm .modal-content { border-radius: 14px !important; overflow: hidden !important; } html body.nd-material-program-page #childrenForm .modal-header { position: relative !important; display: flex !important; align-items: center !important; justify-content: space-between !important; padding: 12px 14px !important; } html body.nd-material-program-page #childrenForm .modal-header h2 { font-size: 16px !important; line-height: 1.25 !important; text-align: left !important; margin: 0 !important; padding-right: 36px !important; } html body.nd-material-program-page #childrenForm .modal-header button, html body.nd-material-program-page #childrenForm .modal-header .close, html body.nd-material-program-page #childrenForm .close { position: absolute !important; right: 10px !important; top: 50% !important; transform: translateY(-50%) !important; width: 34px !important; height: 34px !important; font-size: 28px !important; line-height: 1 !important; color: #334155 !important; opacity: 1 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; padding: 0 !important; margin: 0 !important; } html body.nd-material-program-page #childrenForm .modal-header button *, html body.nd-material-program-page #childrenForm .modal-header .close * { font-size: 28px !important; line-height: 1 !important; color: #334155 !important; opacity: 1 !important; } html body.nd-material-program-page #childrenForm .modal-body { padding: 12px 14px 16px !important; } html body.nd-material-program-page #childrenForm .modal-body > br, html body.nd-material-program-page #childrenForm #addChildNewBlock, html body.nd-material-program-page #childrenForm .childOptions { display: none !important; } html body.nd-material-program-page #childrenForm #listChildToProgram { float: none !important; width: 100% !important; padding: 0 !important; margin: 0 !important; } html body.nd-material-program-page #childrenForm #listChildToProgram .form-group { margin-bottom: 10px !important; } html body.nd-material-program-page #childrenForm #childList h3 { font-size: 12.5px !important; font-weight: 700 !important; line-height: 1.2 !important; white-space: nowrap !important; margin: 0 0 10px 0 !important; } html body.nd-material-program-page #childrenForm #childList label { display: flex !important; align-items: flex-start !important; gap: 8px !important; font-size: 14px !important; font-weight: 400 !important; line-height: 1.35 !important; margin: 0 0 8px 0 !important; padding: 6px 8px !important; background: #f8fafc !important; border-radius: 8px !important; } html body.nd-material-program-page #childrenForm #childList input[type=checkbox] { margin: 3px 0 0 0 !important; width: 15px !important; height: 15px !important; flex-shrink: 0 !important; } html body.nd-material-program-page #childrenForm .modal-body > .form-group:last-child { display: flex !important; flex-direction: column !important; align-items: flex-start !important; gap: 10px !important; margin: 4px 0 0 0 !important; } html body.nd-material-program-page #childrenForm .modal-body > .form-group:last-child > br { display: none !important; } html body.nd-material-program-page #childrenForm a.children-submit { order: -1 !important; margin: 0 !important; } html body.nd-material-program-page #childrenForm .age-sub-error, html body.nd-material-program-page #childrenForm .modal-body p { font-size: 14px !important; line-height: 1.35 !important; margin: 0 !important; } html body.nd-material-program-page #childrenForm .blue-button, html body.nd-material-program-page #childrenForm .light-blue-button { display: inline-flex !important; align-items: center !important; justify-content: center !important; height: 36px !important; min-height: 36px !important; max-height: 36px !important; padding: 0 14px !important; font-size: 13px !important; font-weight: 600 !important; line-height: 1.2 !important; border-radius: 10px !important; width: auto !important; min-width: 140px !important; } "checkbox"] { margin: 2px 0 0 0 !important; width: 15px !important; height: 15px !important; flex-shrink: 0 !important; } html body.nd-material-program-page #childrenForm .blue-button, html body.nd-material-program-page #childrenForm .light-blue-button, html body.nd-material-program-page #childrenForm button[type="submit"], html body.nd-material-program-page #childrenForm input[type="submit"] { display: inline-flex !important; align-items: center !important; justify-content: center !important; height: 36px !important; min-height: 36px !important; max-height: 36px !important; padding: 0 14px !important; font-size: 13px !important; font-weight: 600 !important; line-height: 1.2 !important; border-radius: 10px !important; width: auto !important; min-width: 140px !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline, body.nd-material-program-page .blocks.cards .block_inline .block_el { display: block !important; float: none !important; width: 100% !important; margin: 0 !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline, body.nd-material-program-page .blocks.cards .block_inline .block_el, body.nd-material-program-page .blocks.cards .block_inline .block_el h4, body.nd-material-program-page .blocks.cards .block_inline .block_el .short_info { height: auto !important; min-height: 0 !important; max-height: none !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el br { display: none !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el { padding: 10px 12px !important; background: #ffffff !important; border: 1px solid #e2e8f0 !important; border-radius: 14px !important; box-shadow: 0 2px 8px rgba(15, 23, 42, 0.05) !important; box-sizing: border-box !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el h4, body.nd-material-program-page .blocks.cards .block_inline .block_el h4 a { display: block !important; width: 100% !important; font-size: 13.5px !important; line-height: 1.24 !important; margin: 0 0 6px 0 !important; padding: 0 !important; text-align: left !important; white-space: normal !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el .short_info { margin: 0 0 6px 0 !important; padding: 0 !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el .short_info p { font-size: 12px !important; line-height: 1.25 !important; margin: 0 !important; }',
        'body.nd-material-program-page .blocks.cards .block_inline .block_el a.with_underline { display: block !important; width: 100% !important; font-size: 11px !important; line-height: 1.22 !important; margin: 4px 0 0 0 !important; padding: 0 !important; }',
        'body.nd-parent-statement-page form label, body.nd-parent-statement-page form .control-label { font-size: 12.5px !important; line-height: 1.25 !important; margin-bottom: 4px !important; }'
      ].join(String.fromCharCode(10));
      if (!st.parentNode) document.head.appendChild(st);

      var accServices = document.querySelector('section.personal_account #services.personal_account_icons');
      if (document.body) { document.body.classList.toggle('nd-acc-home-page', !!accServices); }
      if (document.body) { document.body.classList.toggle('nd-parent-profile-update', window.location.pathname.indexOf('/parent/profile/update') !== -1); }
      if (document.body) {
        document.body.classList.toggle('nd-parent-child-page', window.location.pathname.indexOf('/parent/child') !== -1);
        document.body.classList.toggle('nd-create-students-page', window.location.pathname.indexOf('/create/students') !== -1);
        document.body.classList.toggle('nd-parent-cert-page', window.location.pathname.indexOf('/personal/parent/index') !== -1);
        document.body.classList.toggle('nd-parent-statement-page', window.location.pathname.indexOf('/personal/parent/statement/') !== -1);
        var isNotifyPage = window.location.pathname.indexOf('/notify/index') !== -1;
        document.body.classList.toggle('nd-notify-index-page', isNotifyPage);
        document.body.classList.toggle('nd-acc-favorites-page', window.location.pathname.indexOf('/acc/favorites') !== -1);
        var isParentOrders = !!(document.querySelector('.warning-div-block') && document.getElementById('page_filter_form'));
        document.body.classList.toggle('nd-parent-orders-page', isParentOrders);
        var isMaterialsPage = window.location.pathname.indexOf('/materials/index') !== -1 || window.location.pathname === '/search' || window.location.pathname.indexOf('/search/') === 0; var isMaterialProgramPage = window.location.pathname.indexOf('/materials/program/') !== -1; document.body.classList.toggle('nd-material-program-page', isMaterialProgramPage); var hasCatalogFilter = isMaterialsPage || isMaterialProgramPage; if (isMaterialProgramPage) { var revFormPanel = document.querySelector("textarea#TEXT") ? document.querySelector("textarea#TEXT").closest(".panel") : null; var revListBlk = Array.from(document.querySelectorAll(".block.nd-page-fullwidth-wrap")).find(function(b){ return b.textContent.indexOf("Отзывы о программе") !== -1; }); if ((revFormPanel || revListBlk) && !document.getElementById("nd-reviews-open-btn")) { var anchorEl = revListBlk || revFormPanel; var revBtn = document.createElement("button"); revBtn.type = "button"; revBtn.id = "nd-reviews-open-btn"; revBtn.innerHTML = "<svg viewBox=\"0 0 24 24\" width=\"17\" height=\"17\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><polygon points=\"12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2\"></polygon></svg><span>Отзывы</span>"; anchorEl.parentNode.insertBefore(revBtn, anchorEl); var revModal = document.createElement("div"); revModal.id = "nd-reviews-modal"; revModal.innerHTML = "<div class=\"nd-rev-dialog\"><div class=\"nd-flt-modal-head\"><span class=\"nd-flt-modal-title\">Отзывы о программе</span><button type=\"button\" class=\"nd-flt-modal-close\" aria-label=\"Закрыть\">&times;</button></div><div class=\"nd-rev-body\"></div></div>"; document.body.appendChild(revModal); var revBody = revModal.querySelector(".nd-rev-body"); if (revFormPanel) revBody.appendChild(revFormPanel); if (revListBlk) revBody.appendChild(revListBlk); revBtn.addEventListener("click", function() { document.body.classList.add("nd-reviews-modal-open"); revModal.scrollTop = 0; }); revModal.querySelector(".nd-flt-modal-close").addEventListener("click", function() { document.body.classList.remove("nd-reviews-modal-open"); }); revModal.addEventListener("click", function(ev) { if (ev.target === revModal) document.body.classList.remove("nd-reviews-modal-open"); }); } var grpBlk = document.querySelector(".block.show-all-time"); var grpHd = grpBlk ? grpBlk.querySelector(".block_head") : null; if (grpBlk && grpHd && grpHd.dataset.ndTog !== "1") { grpHd.dataset.ndTog = "1"; grpHd.addEventListener("click", function(ev) { ev.preventDefault(); ev.stopPropagation(); grpBlk.classList.toggle("nd-grp-collapsed"); }); } document.querySelectorAll(".block.show-all-time .block_body table").forEach(function(t){ t.style.setProperty("margin", "8px auto", "important"); t.style.setProperty("max-width", "270px", "important"); if (t.parentElement) { t.parentElement.style.setProperty("width", "100%", "important"); t.parentElement.style.setProperty("text-align", "center", "important"); } }); document.querySelectorAll(".block.show-all-time .block_body *").forEach(function(el){ var t = (el.textContent || "").trim(); if (el.children.length <= 2 && (t === "Расписание:" || (t.indexOf("С ") === 0 && t.indexOf(" по ") !== -1))) { el.style.setProperty("display", "block", "important"); el.style.setProperty("width", "100%", "important"); el.style.setProperty("text-align", "center", "important"); el.style.setProperty("margin", "8px auto 4px auto", "important"); } });  var seen = {}; document.querySelectorAll(".block:has(> .block_head)").forEach(function(b) { var h = b.querySelector(".block_head"); var d = b.querySelector(".block_body"); var k = (h ? h.textContent.trim() : "") + "|" + (d ? d.textContent.trim().length : 0); if (seen[k]) b.style.setProperty("display", "none", "important"); else seen[k] = true; }); var pl = document.querySelector("#program_plan + .block_body a.docs-link"); if (pl && pl.dataset.ndRen !== "1") { pl.dataset.ndRen = "1"; pl.textContent = "Скачать"; } var gb = document.querySelector(".block.show-all-time .block_body"); if (gb && gb.dataset.ndFmt !== "1") { gb.dataset.ndFmt = "1"; gb.innerHTML = gb.innerHTML.split("Продолжительность:").join("Продолжительность:<br>"); } document.querySelectorAll(".calendar-month .shedule_info").forEach(function(si) { if (si.dataset.ndFmt !== "1") { si.dataset.ndFmt = "1"; si.innerHTML = si.innerHTML.split(" (").join("<br>("); } }); var gbAll = document.querySelector(".block.show-all-time .block_body"); if (gbAll && gbAll.dataset.ndSched !== "1") { gbAll.dataset.ndSched = "1"; gbAll.innerHTML = gbAll.innerHTML.split("Расписание:").join("<div style=\"margin-top:10px;\"></div>Расписание:").split(" (0").join("<br><span style=\"white-space:nowrap;\">(0").split(")</span>").join(")</span>"); gbAll.querySelectorAll("span, p, div").forEach(function(el) { if (el.children.length === 0 && el.textContent.indexOf(" (") !== -1 && el.textContent.indexOf("202") !== -1) { el.innerHTML = el.textContent.replace(" (", "<br><span style=\"white-space:nowrap;\">(") + "</span>"; } }); } var revFormPanel = document.querySelector("textarea#TEXT") ? document.querySelector("textarea#TEXT").closest(".panel") : null; var revListBlk = Array.from(document.querySelectorAll(".block.nd-page-fullwidth-wrap")).find(function(b){ return b.textContent.indexOf("Отзывы о программе") !== -1; }); if ((revFormPanel || revListBlk) && !document.getElementById("nd-reviews-open-btn")) { var anchorEl = revFormPanel || revListBlk; var revBtn = document.createElement("button"); revBtn.type = "button"; revBtn.id = "nd-reviews-open-btn"; revBtn.innerHTML = "<svg viewBox=\"0 0 24 24\" width=\"17\" height=\"17\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\"><polygon points=\"12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2\"></polygon></svg><span>Отзывы</span>"; anchorEl.parentNode.insertBefore(revBtn, anchorEl); var revModal = document.createElement("div"); revModal.id = "nd-reviews-modal"; revModal.innerHTML = "<div class=\"nd-rev-dialog\"><div class=\"nd-flt-modal-head\"><span class=\"nd-flt-modal-title\">Отзывы о программе</span><button type=\"button\" class=\"nd-flt-modal-close\" aria-label=\"Закрыть\">&times;</button></div><div class=\"nd-rev-body\"></div></div>"; document.body.appendChild(revModal); var revBody = revModal.querySelector(".nd-rev-body"); if (revFormPanel) revBody.appendChild(revFormPanel); if (revListBlk) revBody.appendChild(revListBlk); revBtn.addEventListener("click", function() { document.body.classList.add("nd-reviews-modal-open"); revModal.scrollTop = 0; }); revModal.querySelector(".nd-flt-modal-close").addEventListener("click", function() { document.body.classList.remove("nd-reviews-modal-open"); }); revModal.addEventListener("click", function(ev) { if (ev.target === revModal) document.body.classList.remove("nd-reviews-modal-open"); }); } }
        document.body.classList.toggle('nd-materials-search-page', isMaterialsPage); if (hasCatalogFilter) { var schInfo = document.querySelector('.sch-info'); var fltBox = schInfo ? schInfo.querySelector('.container_info') : null; var fltForm = fltBox ? fltBox.querySelector('form.filters.search-form') : null; if (schInfo && fltBox && fltForm) { var openBtn = document.getElementById('nd-materials-filter-open-btn'); if (!openBtn) { openBtn = document.createElement('button'); openBtn.type = 'button'; openBtn.id = 'nd-materials-filter-open-btn'; schInfo.insertBefore(openBtn, fltBox); openBtn.addEventListener('click', function() { document.body.classList.add('nd-materials-filter-modal-open'); fltBox.scrollTop = 0; }); } var activeCnt = 0; fltForm.querySelectorAll('select').forEach(function(s) { var vals = Array.from(s.selectedOptions).map(function(o){ return o.value; }).filter(function(v){ return v && v !== '-1' && v !== '0'; }); if (vals.length) activeCnt++; }); fltForm.querySelectorAll('input[type="text"], input[type="number"]').forEach(function(inp) { if ((inp.value || '').trim()) activeCnt++; }); fltForm.querySelectorAll('input[type="checkbox"]').forEach(function(cb) { if (cb.checked) activeCnt++; }); openBtn.innerHTML = '<svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polygon points="22 3 2 3 10 12.46 10 19 14 21 14 12.46 22 3"></polygon></svg><span>Фильтры</span>' + (activeCnt > 0 ? '<span class="nd-flt-badge">' + activeCnt + '</span>' : ''); if (!fltForm.querySelector('.nd-flt-modal-head')) { var oldTitle = Array.from(fltForm.children).find(function(c){ return (c.textContent || '').trim().indexOf('Фильтры') !== -1 && c.children.length <= 2; }); if (oldTitle) oldTitle.style.setProperty('display', 'none', 'important'); var mHead = document.createElement('div'); mHead.className = 'nd-flt-modal-head'; mHead.innerHTML = '<span class="nd-flt-modal-title">Фильтры</span><button type="button" class="nd-flt-modal-close" aria-label="Закрыть">&times;</button>'; fltForm.insertBefore(mHead, fltForm.firstChild); mHead.querySelector('.nd-flt-modal-close').addEventListener('click', function() { document.body.classList.remove('nd-materials-filter-modal-open'); }); } if (fltBox.dataset.ndModalBound !== '1') { fltBox.dataset.ndModalBound = '1'; fltBox.addEventListener('click', function(ev) { if (ev.target === fltBox) document.body.classList.remove('nd-materials-filter-modal-open'); }); var subB = fltForm.querySelector('button[name="filter_submit"]'); var rstB = fltForm.querySelector('a[name="filter_reset"]'); if (subB) subB.addEventListener('click', function() { document.body.classList.remove('nd-materials-filter-modal-open'); }); if (rstB) rstB.addEventListener('click', function() { document.body.classList.remove('nd-materials-filter-modal-open'); }); } } var pagUl = document.querySelector('ul.elems_pagination'); if (pagUl) { var items = Array.from(pagUl.children); var actIdx = items.findIndex(function(li){ return li.classList.contains('active'); }); items.forEach(function(li, idx) { var isNav = li.classList.contains('first') || li.classList.contains('prev') || li.classList.contains('next') || li.classList.contains('last'); var txt = (li.textContent || '').trim(); if (isNav) { li.classList.remove('nd-pag-hide'); } else if (txt === '…' || txt === '...') { li.classList.add('nd-pag-hide'); } else if (actIdx !== -1) { li.classList.toggle('nd-pag-hide', Math.abs(idx - actIdx) > 2); } }); } }
        if (hasCatalogFilter) {
          document.querySelectorAll('.bootstrap-select .nd-hidden-dirs').forEach(function(el) { el.classList.remove('nd-hidden-dirs'); });
        }
        if (hasCatalogFilter) { var orgHlp = document.querySelector('.search-org-name-helper'); var orgInp = document.getElementById('org_name'); if (orgHlp) { var closeOrgHlp = function() { orgHlp.classList.add('hidden'); if (orgInp) orgInp.blur(); }; if (orgHlp.querySelector('.nd-org-helper-close') === null) { var xBtn = document.createElement('button'); xBtn.type = 'button'; xBtn.className = 'nd-org-helper-close'; xBtn.innerHTML = '&times;'; xBtn.onclick = function(ev) { ev.preventDefault(); ev.stopPropagation(); closeOrgHlp(); }; orgHlp.appendChild(xBtn); } if (orgHlp.dataset.ndOrgBound !== '1') { orgHlp.dataset.ndOrgBound = '1'; orgHlp.addEventListener('click', function(ev) { if (ev.target && ev.target.closest && ev.target.closest('li.search-result-helper-element')) { setTimeout(function() { closeOrgHlp(); runAll(); }, 30); } }); } } }
        if (isParentOrders) {
          var yrH = document.querySelector('h4.nd-order-year-header');
          if (yrH) yrH.style.setProperty('font-size', '17px', 'important');
          var ordTbl = document.getElementById('ajax_dt');
          if (ordTbl) {
            var oCols = ordTbl.querySelectorAll('col');
            if (oCols[0]) { oCols[0].style.setProperty('width', '46px', 'important'); oCols[0].style.setProperty('min-width', '46px', 'important'); oCols[0].style.setProperty('max-width', '46px', 'important'); }
            ordTbl.querySelectorAll('tr > th:first-child, tr > td:first-child').forEach(function(c) {
              c.style.setProperty('width', '46px', 'important');
              c.style.setProperty('min-width', '46px', 'important');
              c.style.setProperty('max-width', '46px', 'important');
              c.style.setProperty('padding-left', '4px', 'important');
              c.style.setProperty('padding-right', '4px', 'important');
              c.style.setProperty('text-align', 'center', 'important');
            });
          }
        }
        if (isNotifyPage) {
          var bReady = document.querySelector('.notify-ready-all-btn');
          var bArch = document.querySelector('.notify-archive-all-btn');
          if (bReady && bArch && bReady.parentElement && !bReady.parentElement.classList.contains('nd-notify-btns-row')) {
            var row = document.createElement('div');
            row.className = 'nd-notify-btns-row';
            bReady.parentElement.insertBefore(row, bReady);
            row.appendChild(bReady);
            row.appendChild(bArch);
          }
        }
        if (window.location.pathname.indexOf('/personal/parent/statement/issue/') !== -1) {
          var docSel = document.getElementById('DOCUMENTTYPEFK');
          if (docSel && docSel.dataset.ndBirthCertInit !== '1') {
            docSel.dataset.ndBirthCertInit = '1';
            docSel.value = '4';
            docSel.dispatchEvent(new Event('change', { bubbles: true }));
            if (window.jQuery) { try { window.jQuery(docSel).trigger('change'); } catch (eJq) {} }
          }
        }
        if (window.location.pathname.indexOf('/parent/child') !== -1) {
          var chTbl = document.getElementById('datatable');
          if (chTbl) {
            var cols = chTbl.querySelectorAll('col');
            if (cols[5]) { cols[5].style.setProperty('width', '50px', 'important'); cols[5].style.setProperty('min-width', '50px', 'important'); cols[5].style.setProperty('max-width', '50px', 'important'); }
            chTbl.querySelectorAll('tr > th:nth-child(6), tr > td:nth-child(6)').forEach(function(c) {
              c.style.setProperty('width', '50px', 'important');
              c.style.setProperty('min-width', '50px', 'important');
              c.style.setProperty('max-width', '50px', 'important');
              c.style.setProperty('padding-left', '4px', 'important');
              c.style.setProperty('padding-right', '4px', 'important');
              c.style.setProperty('text-align', 'center', 'important');
            });
            chTbl.querySelectorAll('tbody td:last-child').forEach(function(td) {
              var btns = td.querySelectorAll('a, button');
              td.style.setProperty('padding', '6px 6px', 'important');
              td.style.setProperty('width', '84px', 'important');
              td.style.setProperty('min-width', '84px', 'important');
              if (btns.length >= 3) {
                td.style.setProperty('display', 'grid', 'important');
                td.style.setProperty('grid-template-columns', 'repeat(2, 34px)', 'important');
                td.style.setProperty('gap', '4px', 'important');
                td.style.setProperty('justify-content', 'start', 'important');
              } else if (btns.length >= 1) {
                td.style.setProperty('display', 'inline-flex', 'important');
                td.style.setProperty('align-items', 'center', 'important');
                td.style.setProperty('justify-content', 'flex-start', 'important');
                td.style.setProperty('gap', '4px', 'important');
              }
            });
          }
        }
        var noScroll = document.documentElement.scrollHeight <= window.innerHeight + 4;
        document.body.classList.toggle('nd-scroll-not-needed', noScroll);
      }
      var orgRoot = document.querySelector('.org3');
      if (orgRoot) {
        orgRoot.style.setProperty('display', 'block', 'important');
        orgRoot.style.setProperty('position', 'static', 'important');
        orgRoot.style.setProperty('height', 'auto', 'important');
        orgRoot.style.setProperty('max-height', 'none', 'important');
        orgRoot.style.setProperty('overflow', 'visible', 'important');
        orgRoot.querySelectorAll('.grid-item').forEach(function(gi) {
          gi.style.setProperty('position', 'static', 'important');
          gi.style.setProperty('height', 'auto', 'important');
          gi.style.setProperty('margin', '0', 'important');
        });
        orgRoot.querySelectorAll('.panel').forEach(function(pn) {
          pn.classList.remove('nd-acc-head-compact');
          pn.style.setProperty('position', 'relative', 'important');
          pn.style.setProperty('height', 'auto', 'important');
          pn.style.setProperty('max-height', 'none', 'important');
          pn.style.setProperty('min-height', '0', 'important');
          pn.style.setProperty('margin', '0 0 10px 0', 'important');
          pn.style.setProperty('border-radius', '12px', 'important');
          pn.style.setProperty('overflow', 'hidden', 'important');
          var b = pn.querySelector(':scope > .panel-body, .panel-body');
          if (!b) return;
          if (!b.classList.contains('nd-acc-open') && !b.classList.contains('nd-acc-closed')) {
            var initOpen = b.classList.contains('in') || b.classList.contains('show') || (b.style.display !== 'none' && b.offsetHeight > 10);
            b.classList.add(initOpen ? 'nd-acc-open' : 'nd-acc-closed');
          }
        });
        orgRoot.querySelectorAll('.panel-heading').forEach(function(ph) {
ph.style.setProperty('padding', '0 46px 0 16px', 'important');
ph.style.setProperty('height', '44px', 'important');
ph.style.setProperty('min-height', '44px', 'important');
ph.style.setProperty('max-height', '44px', 'important');
ph.style.setProperty('display', 'flex', 'important');
ph.style.setProperty('align-items', 'center', 'important');
});
}
var tpl = document.getElementById('datatable_sch_templates_schedule');
if (tpl) {
var p = tpl.parentElement;
while (p && p !== document.body) {
if (p.id === 'datatable_sch_templates_schedule_wrapper' || p.classList.contains('tab-pane') || p.classList.contains('table-wrap-account')) {
p.style.setProperty('width', '100%', 'important');
p.style.setProperty('max-width', '100%', 'important');
p.style.setProperty('overflow-x', 'auto', 'important');
}
p = p.parentElement;
}
tpl.querySelectorAll('thead th:last-child, tbody td:last-child').forEach(function(cell) {
cell.style.setProperty('min-width', '96px', 'important');
cell.style.setProperty('width', '96px', 'important');
cell.style.setProperty('max-width', '96px', 'important');
cell.style.setProperty('text-align', 'left', 'important');
cell.style.setProperty('padding-left', '2px', 'important');
cell.style.setProperty('padding-right', '18px', 'important');
if (cell.tagName === 'TD') {
cell.querySelectorAll('div').forEach(function(d) {
if (d.children.length === 0) {
d.style.setProperty('display', 'none', 'important');
} else {
d.style.setProperty('display', 'inline-grid', 'important');
d.style.setProperty('grid-template-columns', 'repeat(2, 34px)', 'important');
d.style.setProperty('gap', '4px', 'important');
d.style.setProperty('margin', '0px', 'important');
d.style.setProperty('transform', 'translateX(-14px)', 'important');
}
});
}
});
}
var box = document.querySelector('div.but.margin-between-10');
if (box) {
document.body.classList.add('nd-is-group-view');
document.querySelectorAll('table.detail-view td.nd-profile-field-val a').forEach(function(a) {
a.style.cssText = 'display:inline!important;width:auto!important;height:auto!important;font-size:13.5px!important;line-height:1.3!important;color:#1d4ed8!important;text-decoration:underline!important;';
});
var btns = Array.from(box.querySelectorAll(':scope > a, :scope > button'));
var bArch = btns.find(function(x) { return x.textContent.indexOf('В архив') !== -1; });
var bProg = btns.find(function(x) { return x.textContent.indexOf('К просмотру программы') !== -1; });
if (bArch && bProg && bArch.nextElementSibling === bProg) {
box.insertBefore(bProg, bArch);
}
var mdl = box.querySelector(':scope > .modal');
if (mdl) mdl.style.setProperty('display', 'none', 'important');
box.style.setProperty('display', 'grid', 'important');
box.style.setProperty('grid-template-columns', 'repeat(2, minmax(0, 1fr))', 'important');
box.style.setProperty('gap', '8px', 'important');
box.style.setProperty('width', '100%', 'important');
box.style.setProperty('max-width', '100%', 'important');
box.style.setProperty('margin', '10px 0 14px 0', 'important');
box.style.setProperty('padding', '0 2px', 'important');
box.style.setProperty('box-sizing', 'border-box', 'important');
Array.from(box.querySelectorAll(':scope > a, :scope > button')).forEach(function(btn) {
btn.style.setProperty('display', 'flex', 'important');
btn.style.setProperty('align-items', 'center', 'important');
btn.style.setProperty('justify-content', 'center', 'important');
btn.style.setProperty('gap', '6px', 'important');
btn.style.setProperty('width', '100%', 'important');
btn.style.setProperty('min-width', '0', 'important');
btn.style.setProperty('max-width', '100%', 'important');
btn.style.setProperty('height', '40px', 'important');
btn.style.setProperty('min-height', '40px', 'important');
btn.style.setProperty('margin', '0', 'important');
btn.style.setProperty('padding', '6px 8px', 'important');
btn.style.setProperty('font-size', '12px', 'important');
btn.style.setProperty('line-height', '1.15', 'important');
btn.style.setProperty('text-align', 'center', 'important');
btn.style.setProperty('white-space', 'normal', 'important');
btn.style.setProperty('word-break', 'break-word', 'important');
btn.style.setProperty('border-radius', '8px', 'important');
btn.style.setProperty('box-sizing', 'border-box', 'important');
});
} else {
document.body.classList.remove('nd-is-group-view');
}
document.querySelectorAll('table:not(.detail-view) td:last-child').forEach(function(td) {
var links = td.querySelectorAll('a, button');
if (links.length === 1 && links.item(0).textContent.trim().length <= 2) {
var b = links.item(0);
b.style.setProperty('width', '42px', 'important');
b.style.setProperty('min-width', '42px', 'important');
b.style.setProperty('height', '42px', 'important');
b.style.setProperty('min-height', '42px', 'important');
b.style.setProperty('display', 'inline-flex', 'important');
b.style.setProperty('align-items', 'center', 'important');
b.style.setProperty('justify-content', 'center', 'important');
b.style.setProperty('border-radius', '10px', 'important');
var img = b.querySelector('img, i');
if (img) {
img.style.setProperty('width', '18px', 'important');
img.style.setProperty('height', '18px', 'important');
img.style.setProperty('font-size', '16px', 'important');
}
}
});
Array.from(document.querySelectorAll('button, input[type=submit], a.blue-button')).forEach(function(fb) {
if ((fb.textContent || fb.value || '').trim() === 'Фильтровать') {
fb.style.setProperty('display', 'inline-flex', 'important');
fb.style.setProperty('align-items', 'center', 'important');
fb.style.setProperty('justify-content', 'center', 'important');
fb.style.setProperty('text-align', 'center', 'important');
}
});
var cal = document.getElementById('ScheduleCalendar');
if (cal) {
var cw = cal.closest('.schedule-calendar-wrap');
if (cw) cw.style.setProperty('display', 'none', 'important');
var hb = document.querySelector('.hours-block');
if (hb) {
hb.style.setProperty('display', 'flex', 'important');
hb.style.setProperty('flex-wrap', 'nowrap', 'important');
hb.style.setProperty('align-items', 'center', 'important');
hb.style.setProperty('justify-content', 'space-between', 'important');
hb.style.setProperty('gap', '4px', 'important');
hb.style.setProperty('width', '100%', 'important');
hb.style.setProperty('box-sizing', 'border-box', 'important');
hb.style.setProperty('padding', '7px 6px', 'important');
hb.style.setProperty('border-radius', '8px', 'important');
hb.style.setProperty('white-space', 'nowrap', 'important');
hb.style.setProperty('font-size', '10px', 'important');
hb.style.setProperty('letter-spacing', '-0.2px', 'important');
var hl = hb.querySelector('.hours-label');
if (hl) {
hl.style.setProperty('white-space', 'nowrap', 'important');
hl.style.setProperty('flex', '1 1 auto', 'important');
hl.style.setProperty('font-size', '10px', 'important');
}
var hv = hb.querySelector('.hours-values');
if (hv) {
hv.style.setProperty('font-weight', '700', 'important');
hv.style.setProperty('white-space', 'nowrap', 'important');
hv.style.setProperty('font-size', '10.5px', 'important');
}
}
document.querySelectorAll('.programs-container p.but').forEach(function(pBut) {
if (pBut.closest('table')) return;
pBut.style.setProperty('display', 'grid', 'important');
pBut.style.setProperty('grid-template-columns', 'repeat(2, minmax(0, 1fr))', 'important');
pBut.style.setProperty('gap', '8px', 'important');
pBut.style.setProperty('width', '100%', 'important');
pBut.style.setProperty('margin', '0 0 8px 0', 'important');
pBut.style.setProperty('padding', '0', 'important');
pBut.style.setProperty('box-sizing', 'border-box', 'important');
var items = Array.from(pBut.querySelectorAll(':scope > a, :scope > button'));
items.forEach(function(btn, idx) {
btn.style.setProperty('display', 'flex', 'important');
btn.style.setProperty('align-items', 'center', 'important');
btn.style.setProperty('justify-content', 'center', 'important');
btn.style.setProperty('gap', '5px', 'important');
btn.style.setProperty('width', '100%', 'important');
btn.style.setProperty('min-width', '0', 'important');
btn.style.setProperty('max-width', '100%', 'important');
btn.style.setProperty('height', '38px', 'important');
btn.style.setProperty('min-height', '38px', 'important');
btn.style.setProperty('margin', '0', 'important');
btn.style.setProperty('padding', '4px 6px', 'important');
btn.style.setProperty('font-size', '11.5px', 'important');
btn.style.setProperty('line-height', '1.15', 'important');
btn.style.setProperty('text-align', 'center', 'important');
btn.style.setProperty('white-space', 'normal', 'important');
btn.style.setProperty('word-break', 'break-word', 'important');
btn.style.setProperty('border-radius', '8px', 'important');
btn.style.setProperty('box-sizing', 'border-box', 'important');
if (items.length % 2 === 1 && idx === items.length - 1) {
btn.style.setProperty('grid-column', '1 / -1', 'important');
}
});
});
}
var jTbl = document.getElementById('journal_schedule');
if (jTbl) {
var jSt = document.getElementById('nd-journal-style') || document.createElement('style');
jSt.id = 'nd-journal-style';
jSt.textContent = [
'div.but.small-btn { display: grid !important; grid-template-columns: repeat(2, minmax(0, 1fr)) !important; gap: 8px !important; width: 100% !important; max-width: 100% !important; margin: 8px 0 10px 0 !important; padding: 0 !important; box-sizing: border-box !important; }',
'div.but.small-btn > label.sr-only { display: none !important; }',
'div.but.small-btn > a, div.but.small-btn > button { display: flex !important; align-items: center !important; justify-content: center !important; gap: 5px !important; width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 38px !important; min-height: 38px !important; margin: 0 !important; padding: 4px 8px !important; font-size: 10.5px !important; line-height: 1.15 !important; padding: 0 2px !important; text-align: center !important; white-space: normal !important; word-break: break-word !important; border-radius: 8px !important; box-sizing: border-box !important; }',
'div.but.small-btn > button.export-journal-modal, div.but.small-btn > a:last-child { grid-column: 1 / -1 !important; }',
'.nd-month-nav-row { display: flex !important; align-items: center !important; justify-content: space-between !important; gap: 8px !important; width: 100% !important; max-width: 100% !important; margin: 6px 0 10px 0 !important; padding: 0 !important; box-sizing: border-box !important; }',
'.nd-month-nav-row > a, .nd-month-nav-row > button { flex: 0 0 42px !important; width: 42px !important; min-width: 42px !important; max-width: 42px !important; height: 38px !important; min-height: 38px !important; margin: 0 !important; padding: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; border-radius: 8px !important; box-sizing: border-box !important; }',
'.nd-month-nav-row > select#month { flex: 1 1 auto !important; width: auto !important; min-width: 0 !important; height: 38px !important; min-height: 38px !important; margin: 0 !important; text-align: center !important; padding: 4px 24px 4px 10px !important; background-color: #ffffff !important; border: 1px solid #cbd5e1 !important; color: #0f172a !important; font-size: 12px !important; font-weight: 600 !important; border-radius: 8px !important; box-sizing: border-box !important; }',
'.journal-schedule-container { display: block !important; width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; box-sizing: border-box !important; }',
'#journal_schedule { display: table !important; width: max-content !important; min-width: 100% !important; font-size: 10px !important; line-height: 1.05 !important; border-collapse: separate !important; }',
'#journal_schedule thead { display: table-header-group !important; }',
'#journal_schedule tbody { display: table-row-group !important; }',
'#journal_schedule tr { display: table-row !important; height: auto !important; min-height: 0 !important; }',
'#journal_schedule th, #journal_schedule td { display: table-cell !important; padding: 2px 4px !important; font-size: 10px !important; line-height: 1.05 !important; vertical-align: middle !important; height: auto !important; min-height: 0 !important; }',
'#journal_schedule th.hidden, #journal_schedule td.hidden { display: none !important; }',
'#journal_schedule tbody tr { height: 28px !important; max-height: 32px !important; }',
'#journal_schedule tbody td { height: 28px !important; padding: 2px 4px !important; }',
'#journal_schedule tbody td * { margin: 0 !important; padding: 0 !important; line-height: 1.05 !important; }',
'#journal_schedule .col-number { width: 34px !important; min-width: 34px !important; max-width: 34px !important; left: 0px !important; text-align: center !important; padding: 2px !important; font-size: 9.5px !important; white-space: nowrap !important; }',
'#journal_schedule .col-name { width: 126px !important; min-width: 126px !important; max-width: 126px !important; left: 34px !important; white-space: normal !important; word-break: normal !important; overflow-wrap: normal !important; hyphens: none !important; line-height: 1.05 !important; text-align: left !important; padding: 2px 5px !important; font-size: 9.5px !important; }',
'#journal_schedule tbody td.col-name a { font-size: 9.5px !important; line-height: 1.05 !important; display: inline !important; }',
'#journal_schedule thead th.col-name { text-align: center !important; font-size: 11px !important; }',
'#journal_schedule thead th:not(.col-number):not(.col-name):not(.hidden), #journal_schedule tbody td:not(.col-number):not(.col-name):not(.hidden) { width: 82px !important; min-width: 82px !important; max-width: 86px !important; text-align: center !important; padding: 4px 3px !important; white-space: normal !important; word-break: break-word !important; overflow-wrap: break-word !important; }',
'#journal_schedule thead th:not(.col-number):not(.col-name) * { white-space: normal !important; word-break: break-word !important; overflow-wrap: break-word !important; max-width: 100% !important; font-size: 9.5px !important; font-weight: 500 !important; line-height: 1.1 !important; }',
'html body #journal_schedule thead th div a.day-number, html body #journal_schedule thead th a.day-number { display: block !important; font-size: 22px !important; font-weight: 800 !important; line-height: 1.05 !important; margin-bottom: 2px !important; }',
'#journal_schedule tbody td:not(.col-number):not(.col-name) { font-size: 11px !important; font-weight: 600 !important; }'
].join(String.fromCharCode(10));
if (!jSt.parentNode) document.head.appendChild(jSt);
var monthSel = document.getElementById('month');
if (monthSel && !document.querySelector('.nd-month-nav-row')) {
var prevBtn = null, nextBtn = null;
document.querySelectorAll('a.blue-button, button.blue-button').forEach(function(b) {
if (b.closest('#journal_schedule')) return;
var ico = b.querySelector('.fa-chevron-left, .fa-angle-left, .glyphicon-chevron-left');
var icoR = b.querySelector('.fa-chevron-right, .fa-angle-right, .glyphicon-chevron-right');
var txt = (b.textContent || '').trim();
if (ico || txt === '<' || txt === '‹') prevBtn = b;
if (icoR || txt === '>' || txt === '›') nextBtn = b;
});
var anchor = prevBtn ? prevBtn.parentElement : (jTbl.closest('.journal-schedule-container') || jTbl);
var navRow = document.createElement('div');
navRow.className = 'nd-month-nav-row';
if (prevBtn && prevBtn.parentElement) {
prevBtn.parentElement.insertBefore(navRow, prevBtn);
navRow.appendChild(prevBtn);
navRow.appendChild(monthSel);
if (nextBtn) navRow.appendChild(nextBtn);
} else {
anchor.parentNode.insertBefore(navRow, anchor);
navRow.appendChild(monthSel);
}
}
jTbl.querySelectorAll('thead th a.day-number').forEach(function(dn) {
dn.style.setProperty('display', 'block', 'important');
dn.style.setProperty('font-size', '22px', 'important');
dn.style.setProperty('font-weight', '800', 'important');
dn.style.setProperty('line-height', '1.05', 'important');
});
}
var oForm = document.querySelector('.filters-order #page_filter_form');
if (oForm) {
  var oSel = Array.from(oForm.querySelectorAll('.btn-group')).filter(function(g) { return !g.classList.contains('date-range'); });
  oSel.forEach(function(g, idx) {
    g.style.setProperty('display', 'block', 'important');
    g.style.setProperty('width', '100%', 'important');
    g.style.setProperty('max-width', '100%', 'important');
    g.style.setProperty('min-width', '0px', 'important');
    if (oSel.length % 2 === 1 && idx === oSel.length - 1) {
      g.style.setProperty('grid-column', '1 / -1', 'important');
    }
  });
  var oBtns = oForm.querySelector('.but, .nd-order-btns-row');
  if (oBtns) {
    oBtns.style.setProperty('grid-column', '1 / -1', 'important');
    oBtns.style.setProperty('display', 'grid', 'important');
    oBtns.style.setProperty('grid-template-columns', 'repeat(2, minmax(0, 1fr))', 'important');
    oBtns.style.setProperty('gap', '6px', 'important');
    oBtns.style.setProperty('width', '100%', 'important');
  }
}
} catch (eAll) {}
}
if (!window.__ndCleanMasterClick) {
window.__ndCleanMasterClick = true;
document.addEventListener('click', function(e) {
var h = e.target.closest('.org3 .panel-heading');
if (h) {
var p = h.closest('.panel');
var b = p ? p.querySelector(':scope > .panel-body, .panel-body') : null;
if (b) {
e.preventDefault();
e.stopPropagation();
e.stopImmediatePropagation();
var isOpen = b.classList.contains('nd-acc-open');
var nextOpen = !isOpen;
b.classList.toggle('nd-acc-open', nextOpen);
b.classList.toggle('nd-acc-closed', !nextOpen);
b.classList.toggle('in', nextOpen);
b.classList.toggle('show', nextOpen);
b.style.setProperty('display', nextOpen ? 'block' : 'none', 'important');
b.style.setProperty('height', nextOpen ? 'auto' : '0px', 'important');
if (p) {
p.classList.remove('nd-acc-head-compact');
p.style.setProperty('height', 'auto', 'important');
p.style.setProperty('max-height', 'none', 'important');
}
h.classList.toggle('collapsed', !nextOpen);
var orgR = document.querySelector('.org3');
if (orgR) orgR.style.setProperty('height', 'auto', 'important'); if (window.location.pathname === '/' || window.location.pathname === '') { var sb = document.querySelector('.nd-search-hero-box'); if (sb) { sb.classList.remove('nd-hidden-block'); sb.style.setProperty('display', 'flex', 'important'); } }
}
}
}, true);
}
runAll();
setTimeout(runAll, 300);
setTimeout(runAll, 900);
var tMst = null;
var obsMst = new MutationObserver(function(muts) { if (muts && muts.length && muts.every(function(m){ var t = m.target; return t && t.closest && (t.id === 'nd-lk-modal-backdrop' || t.closest('#nd-lk-modal-backdrop')); })) return;
if (tMst) clearTimeout(tMst);
tMst = setTimeout(runAll, 250);
});
if (document.body) obsMst.observe(document.body, { childList: true, subtree: true });
})();
''');
} catch (e) {}
}
void _initConnectivityListener() {
_connectivitySubscription = Connectivity()
.onConnectivityChanged
.listen((List results) {
final isOnline = results.any((r) => r != ConnectivityResult.none);
if (isOnline && !hasInternetConnection.value) {
retryConnection();
}
});
}
Future _updateHistoryState() async {
canGoBackHistory.value = await webViewController.canGoBack();
canGoForwardHistory.value = await webViewController.canGoForward();
}
Future retryConnection() async {
hasInternetConnection.value = true;
loadingPercentage.value = 0;
isLoading.value = true;
await webViewController.reload();
}
Future pullToRefresh() async {
hasInternetConnection.value = true;
await webViewController.reload();
}
Future launchExternalUrl(String targetUrl) async {
final uri = Uri.tryParse(targetUrl);
if (uri != null) {
try {
if (await canLaunchUrl(uri)) {
await launchUrl(uri, mode: LaunchMode.externalApplication);
return;
}
} catch (e) {}
}
Get.snackbar(
'Ошибка',
'Не удалось открыть ссылку',
snackPosition: SnackPosition.BOTTOM,
);
}
Future canGoBack() async => await webViewController.canGoBack();
Future goBack() async {
if (await canGoBack()) {
await webViewController.goBack();
await _updateHistoryState();
}
}
Future goForward() async {
if (await webViewController.canGoForward()) {
await webViewController.goForward();
await _updateHistoryState();
}
}
Future shareCurrentUrl() async {
final urlToShare = currentUrl.value.isNotEmpty ? currentUrl.value : url;
final title =
currentTitle.value.isNotEmpty ? currentTitle.value : AppConfig.appName;
await Share.share(urlToShare, subject: title);
}
Future copyCurrentUrl() async {
final urlToCopy = currentUrl.value.isNotEmpty ? currentUrl.value : url;
await Clipboard.setData(ClipboardData(text: urlToCopy));
Get.snackbar(
'Скопировано',
'Ссылка скопирована в буфер обмена',
snackPosition: SnackPosition.BOTTOM,
duration: const Duration(seconds: 2),
margin: const EdgeInsets.all(16),
);
}
Future openInExternalBrowser() async {
final urlToOpen = currentUrl.value.isNotEmpty ? currentUrl.value : url;
await launchExternalUrl(urlToOpen);
}
bool handleExitPress() {
if (!AppConfig.enableDoubleTapExit) return true;
final now = DateTime.now();
if (_lastBackPressTime == null ||
now.difference(_lastBackPressTime!) > AppConfig.doubleTapExitDuration) {
_lastBackPressTime = now;
Get.rawSnackbar(
message: 'Нажмите «Назад» ещё раз для выхода',
duration: AppConfig.doubleTapExitDuration,
snackPosition: SnackPosition.BOTTOM,
margin: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
borderRadius: 12,
);
return false;
}
return true;
}
}
