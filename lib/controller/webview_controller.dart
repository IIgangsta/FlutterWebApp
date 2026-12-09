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
      'html, body { width: 100% !important; max-width: 100vw !important; overflow-x: hidden !important; -webkit-text-size-adjust: 100% !important; margin: 0 !important; padding: 0 !important; position: relative !important; }',
      '*, *::before, *::after { box-sizing: border-box !important; }',

      /* 1. Шапка и кнопка бургер-меню строго в правом верхнем углу */
      'header, nav, .header, .navbar, .nd-header-root { position: relative !important; top: auto !important; left: auto !important; right: auto !important; width: 100% !important; max-width: 100vw !important; height: auto !important; min-height: 46px !important; max-height: none !important; padding: 4px 10px !important; margin: 0 0 6px 0 !important; background: #ffffff !important; display: block !important; overflow: visible !important; z-index: 1030 !important; }',
      'header > .container, .navbar > .container { position: relative !important; width: 100% !important; max-width: 100% !important; padding: 0 !important; margin: 0 !important; display: block !important; }',
      '.header__content, .header__submenu, .banner, .main-banner { display: none !important; height: 0 !important; min-height: 0 !important; margin: 0 !important; padding: 0 !important; }',
      'header img, nav img, .nd-header-root img { max-height: 24px !important; width: auto !important; flex-shrink: 0 !important; }',
      '.header__top, .nd-header-fixed, header .navbar-header { position: relative !important; display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: flex-start !important; width: 100% !important; min-height: 38px !important; height: auto !important; padding: 0 42px 0 0 !important; margin: 0 !important; gap: 8px !important; float: none !important; }',
      '.header__logo-link, .nd-header-title-wrap, header .navbar-brand { position: static !important; transform: none !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; width: auto !important; max-width: 100% !important; flex: 1 1 auto !important; text-align: left !important; display: flex !important; flex-direction: column !important; justify-content: center !important; float: none !important; }',
      '.nd-header-title-wrap * { position: static !important; transform: none !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; font-size: 9px !important; line-height: 1.12 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; text-align: left !important; }',
      'header button.navbar-toggle, header .menu-btn, .header__burger, .menu-btn, .nd-header-fixed button, .navbar-toggler, [class*="burger"], [class*="hamburger"] { position: absolute !important; top: 2px !important; right: 0 !important; left: auto !important; bottom: auto !important; transform: none !important; width: 34px !important; height: 34px !important; min-width: 34px !important; min-height: 34px !important; max-width: 34px !important; max-height: 34px !important; padding: 4px !important; margin: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; z-index: 1060 !important; pointer-events: auto !important; cursor: pointer !important; float: none !important; }',
'header button svg, nav button svg, .nd-header-root button svg, .navbar-toggler svg, header button img, nav button img, .nd-header-root button img { width: 22px !important; height: 22px !important; max-width: 22px !important; max-height: 22px !important; }',
'.header__menu, .logo_menu_wrap, #bs-navbar-collapse-1 { position: static !important; width: 100% !important; max-width: 100% !important; padding: 6px 0 2px 0 !important; margin: 0 !important; float: none !important; }',
'#bs-navbar-collapse-1.collapse:not(.in):not(.show) { display: none !important; }',
'#bs-navbar-collapse-1.in, #bs-navbar-collapse-1.show { display: block !important; }',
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
/* 5. Карточки главной и Личного кабинета */
'.nd-grid-3, .account-menu { display: grid !important; visibility: visible !important; opacity: 1 !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 7px !important; width: 100% !important; height: auto !important; margin-top: 0 !important; margin-bottom: 6px !important; }',
'.nd-lk-tiles-parent, .account-menu { background: transparent !important; box-shadow: none !important; border: none !important; padding: 0 !important; }',
'.nd-grid-3::before, .nd-grid-3::after, .nd-grid-3 *::before, .nd-grid-3 *::after, .account-menu::before, .account-menu::after, .account-menu *::before, .account-menu *::after { display: none !important; content: none !important; background: none !important; }',
'.nd-grid-3 > *, .account-menu > * { position: relative !important; overflow: hidden !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 0 !important; padding: 10px 4px !important; min-height: 78px !important; height: auto !important; background: #ffffff !important; border: 1px solid #dbe4ee !important; border-radius: 12px !important; box-shadow: 0 1px 3px rgba(0,0,0,0.04) !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; gap: 6px !important; text-align: center !important; }',
'.nd-grid-3 > * > a, .account-menu > * > a { border: none !important; box-shadow: none !important; background: transparent !important; width: 100% !important; min-height: 76px !important; height: auto !important; padding: 8px 4px !important; margin: 0 !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; gap: 6px !important; }',
'.nd-grid-3 *, .account-menu * { font-size: 10px !important; font-weight: 400 !important; line-height: 1.15 !important; word-break: normal !important; overflow-wrap: break-word !important; hyphens: auto !important; margin: 0 !important; padding-top: 0 !important; padding-bottom: 0 !important; }',
'.nd-grid-3 img, .nd-grid-3 svg, .account-menu img, .account-menu svg { margin: 0 0 4px 0 !important; width: 22px !important; height: 22px !important; max-width: 22px !important; max-height: 22px !important; }',
/* 6. Второй ряд карточек: Сертификаты */
'.nd-grid-3-certs { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 7px !important; width: 100% !important; margin-top: 0 !important; margin-bottom: 6px !important; }',
'.nd-grid-3-certs > * { width: 100% !important; max-width: 100% !important; min-width: 0 !important; flex: none !important; margin: 0 !important; padding: 10px 6px 5px 7px !important; min-height: 114px !important; height: auto !important; border-radius: 12px !important; display: flex !important; flex-direction: column !important; justify-content: space-between !important; align-items: stretch !important; gap: 4px !important; overflow: hidden !important; position: relative !important; background-position: right 5px bottom 5px !important; background-size: 52px auto !important; background-repeat: no-repeat !important; }',
'.nd-grid-3-certs > * > a, .nd-grid-3-certs > * > div { width: 100% !important; height: auto !important; min-height: 98px !important; margin: 0 !important; padding: 0 !important; display: flex !important; flex-direction: column !important; justify-content: space-between !important; align-items: stretch !important; gap: 4px !important; position: static !important; background-position: right bottom !important; background-size: 52px auto !important; background-repeat: no-repeat !important; }',
'.nd-grid-3-certs .nd-cert-text { position: relative !important; z-index: 3 !important; font-size: 10px !important; line-height: 1.18 !important; font-weight: 400 !important; text-align: left !important; margin: 0 !important; padding: 0 !important; width: 100% !important; max-width: 100% !important; word-break: normal !important; overflow-wrap: break-word !important; order: -1 !important; }',
'.nd-grid-3-certs .nd-cert-icons-row { display: flex !important; flex-direction: row !important; align-items: center !important; justify-content: flex-end !important; gap: 5px !important; width: 100% !important; min-height: 52px !important; margin-top: auto !important; position: static !important; z-index: 1 !important; }',
'.nd-grid-3-certs img, .nd-grid-3-certs svg { position: static !important; inset: auto !important; top: auto !important; left: auto !important; right: auto !important; bottom: auto !important; transform: none !important; max-width: 52px !important; max-height: 52px !important; width: 52px !important; height: 52px !important; object-fit: contain !important; margin: 0 !important; flex-shrink: 1 !important; }',
/* 7. Внутренние страницы, хлебные крошки, таблицы */
'.nd-breadcrumb-row, .breadcrumb { display: flex !important; flex-direction: row !important; flex-wrap: wrap !important; align-items: center !important; gap: 4px !important; width: 100% !important; max-width: 100% !important; padding: 4px 8px !important; margin: 0 0 6px 0 !important; }',
'.nd-breadcrumb-row *, .breadcrumb li, .breadcrumb a, .breadcrumb span { font-size: 11px !important; line-height: 1.2 !important; margin: 0 !important; padding: 0 !important; white-space: normal !important; word-break: break-word !important; max-width: 100% !important; }',
'.nd-page-fullwidth-wrap { display: block !important; width: 100% !important; max-width: 100vw !important; min-width: 0 !important; padding-left: 6px !important; padding-right: 6px !important; margin-left: 0 !important; margin-right: 0 !important; overflow-x: hidden !important; }',
'.nd-page-title-fit { font-size: 16px !important; line-height: 1.25 !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; padding: 4px 2px !important; margin: 4px 0 6px 0 !important; text-align: left !important; }',
'.nd-article-card, .nd-cert-doc-card { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; margin: 4px 0 8px 0 !important; padding: 12px 14px !important; overflow-x: hidden !important; text-align: left !important; background-image: none !important; }',
'.nd-cert-doc-card::before, .nd-cert-doc-card::after, .nd-cert-doc-card *::before, .nd-cert-doc-card *::after { display: none !important; content: none !important; background-image: none !important; }',
'.nd-cert-doc-card img, .nd-cert-doc-card svg, .nd-cert-doc-card .v-image, .nd-cert-doc-card .v-responsive, .nd-cert-doc-card i { display: none !important; width: 0 !important; height: 0 !important; opacity: 0 !important; }',
'.nd-article-card *, .nd-cert-doc-card * { max-width: 100% !important; min-width: 0 !important; width: auto !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; background-image: none !important; }',
'.nd-cert-doc-card h1, .nd-cert-doc-card h2, .nd-cert-doc-card h3 { font-size: 15px !important; line-height: 1.25 !important; margin-bottom: 8px !important; text-align: left !important; }',
'.nd-cert-doc-card p, .nd-cert-doc-card div, .nd-cert-doc-card span, .nd-cert-doc-card li { font-size: 11.5px !important; line-height: 1.38 !important; text-align: left !important; }',
'.nd-article-card p, .nd-article-card div, .nd-article-card span, .nd-article-card li { font-size: 12.5px !important; line-height: 1.4 !important; text-align: left !important; }',
'.nd-article-card img, .nd-article-card video, .nd-article-card iframe { width: 100% !important; max-width: 100% !important; height: auto !important; max-height: 240px !important; object-fit: contain !important; }',
'.nd-article-meta-row { display: flex !important; flex-direction: row !important; flex-wrap: wrap !important; justify-content: space-between !important; align-items: center !important; gap: 4px !important; width: 100% !important; max-width: 100% !important; font-size: 11px !important; margin-bottom: 8px !important; }',
'.nd-lk-docs-box, .nd-hidden-docs { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
'.dataTables_wrapper { width: 100% !important; max-width: 100% !important; overflow-x: auto !important; -webkit-overflow-scrolling: touch !important; }',
'.dataTables_scroll, .dataTables_scrollHead, .dataTables_scrollBody { overflow: visible !important; width: max-content !important; min-width: 100% !important; }',
'table.dataTable th, table.dataTable td { white-space: normal !important; min-width: 90px !important; max-width: 220px !important; padding: 6px 8px !important; font-size: 12px !important; line-height: 1.25 !important; vertical-align: middle !important; }',
'table.dataTable th:first-child, table.dataTable td:first-child { min-width: 45px !important; max-width: 70px !important; }',
'.dataTables_paginate { width: 100% !important; display: flex !important; justify-content: center !important; padding: 6px 0 !important; }',
'.dataTables_paginate .pagination { display: flex !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: center !important; gap: 3px !important; margin: 0 !important; }',
'.dataTables_paginate .paginate_button a, .dataTables_paginate .page-link { min-width: 26px !important; width: auto !important; height: 28px !important; padding: 0 7px !important; font-size: 12px !important; }',
'.nd-filter-btns-3, .nd-group-btns-3 { display: grid !important; grid-template-columns: repeat(3, minmax(0, 1fr)) !important; gap: 6px !important; width: 100% !important; margin: 6px 0 !important; }',
'.nd-filter-btns-3 > *, .nd-group-btns-3 > * { width: 100% !important; min-width: 0 !important; max-width: 100% !important; height: 38px !important; min-height: 38px !important; max-height: 38px !important; padding: 0 4px !important; margin: 0 !important; font-size: 11px !important; line-height: 1.15 !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; text-align: center !important; }',
/* 8. Подвал */
'footer, .footer, .nd-footer-root { position: static !important; padding-top: 6px !important; padding-bottom: 8px !important; margin-top: 4px !important; margin-bottom: 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-title-box { padding: 5px 8px !important; margin: 0 0 3px 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-title-box * { line-height: 1.08 !important; margin-top: 0 !important; margin-bottom: 1px !important; padding-top: 0 !important; padding-bottom: 0 !important; font-size: 9.5px !important; }',
'.nd-footer-title-box img { max-height: 22px !important; width: auto !important; }',
'.nd-footer-bottom-row { display: flex !important; flex-direction: row !important; flex-wrap: nowrap !important; align-items: center !important; justify-content: space-between !important; gap: 4px !important; width: 100% !important; padding: 5px 6px !important; margin: 0 !important; min-height: 0 !important; height: auto !important; }',
'.nd-footer-bottom-row > * { flex: 1 1 0 !important; min-width: 0 !important; margin: 0 !important; padding: 0 !important; min-height: 0 !important; height: auto !important; text-align: center !important; }',
'.nd-footer-bottom-row * { font-size: 7.5px !important; line-height: 1.1 !important; margin: 0 !important; padding: 0 !important; white-space: normal !important; word-break: break-word !important; }',
'.nd-footer-bottom-row svg, .nd-footer-bottom-row img { max-width: 10px !important; max-height: 10px !important; display: inline-block !important; vertical-align: middle !important; }',
/* 9. Модальное окно "Личный кабинет / Вход через ГИС ЕЛК" (#loginForm) */
'#loginForm, body > #loginForm { position: fixed !important; top: 0 !important; left: 0 !important; right: 0 !important; bottom: 0 !important; width: 100vw !important; max-width: 100vw !important; height: 100vh !important; background: rgba(15, 23, 42, 0.55) !important; z-index: 99999 !important; margin: 0 !important; padding: 64px 12px 16px 12px !important; overflow-y: auto !important; transform: none !important; }',
'#loginForm.in, #loginForm.show, #loginForm.nd-modal-open { display: block !important; opacity: 1 !important; visibility: visible !important; }',
'#loginForm:not(.in):not(.show):not(.nd-modal-open) { display: none !important; }',
'#loginForm .modal-dialog { position: relative !important; top: auto !important; left: auto !important; right: auto !important; transform: none !important; width: 100% !important; max-width: 340px !important; margin: 0 auto !important; padding: 0 !important; }',
'#loginForm .modal-content { position: relative !important; width: 100% !important; height: auto !important; min-height: 0 !important; padding: 16px 16px 20px 16px !important; border-radius: 14px !important; background: #ffffff !important; box-shadow: 0 10px 30px rgba(0,0,0,0.25) !important; display: flex !important; flex-direction: column !important; align-items: center !important; }',
'#loginForm .modal-header { position: static !important; width: 100% !important; min-height: 36px !important; padding: 2px 34px 10px 34px !important; margin: 0 !important; background: #ffffff !important; border-bottom: 1px solid #e2e8f0 !important; display: flex !important; align-items: center !important; justify-content: center !important; }',
'#loginForm .modal-header h1, #loginForm .modal-header h2, #loginForm .modal-header h3, #loginForm .modal-header .modal-title { white-space: nowrap !important; font-size: 19px !important; font-weight: 700 !important; line-height: 1.2 !important; margin: 0 auto !important; padding: 0 !important; text-align: center !important; color: #0f172a !important; }',
'#loginForm button.close, #loginForm .close { position: absolute !important; top: 8px !important; right: 10px !important; left: auto !important; transform: none !important; width: 32px !important; height: 32px !important; min-width: 32px !important; min-height: 32px !important; font-size: 26px !important; line-height: 1 !important; color: #334155 !important; opacity: 1 !important; background: transparent !important; border: none !important; display: flex !important; align-items: center !important; justify-content: center !important; padding: 0 !important; margin: 0 !important; z-index: 50 !important; }',
'#loginForm .modal-body { width: 100% !important; padding: 16px 0 4px 0 !important; margin: 0 !important; background: #ffffff !important; box-shadow: none !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; }',
'#loginForm .modal-body > *, #loginForm .modal-body form, #loginForm .modal-body .form-group, #loginForm .modal-body .row-fluid, #loginForm .modal-body .span12 { width: 100% !important; padding: 0 !important; margin: 0 !important; border: none !important; box-shadow: none !important; background: transparent !important; display: flex !important; flex-direction: column !important; align-items: center !important; justify-content: center !important; float: none !important; }',
'#loginForm .modal-body br, #loginForm .modal-footer { display: none !important; height: 0 !important; margin: 0 !important; padding: 0 !important; }',
'#loginForm #esia_login_link, #loginForm .black-blue-button, #loginForm a, #loginForm .btn, #loginForm button:not(.close) { display: inline-flex !important; align-items: center !important; justify-content: center !important; width: auto !important; min-width: 220px !important; max-width: 100% !important; height: 42px !important; min-height: 42px !important; max-height: 42px !important; padding: 0 24px !important; margin: 0 auto !important; float: none !important; white-space: nowrap !important; font-size: 15px !important; font-weight: 600 !important; border-radius: 10px !important; text-align: center !important; }',
/* 10. Страница "Вход в систему" (/Account/Login) */
'.nd-oo-login-parent-reset { display: block !important; width: 100% !important; max-width: 100% !important; min-width: 0 !important; padding: 0 !important; margin: 0 !important; min-height: 0 !important; height: auto !important; flex: none !important; }',
'.nd-oo-login-card { display: block !important; width: 78% !important; max-width: 78% !important; margin: 12px auto !important; padding: 14px 14px !important; border-radius: 12px !important; box-shadow: 0 2px 10px rgba(0,0,0,0.08) !important; border: 1px solid #e2e8f0 !important; text-align: left !important; }',
'.nd-oo-login-card h1, .nd-oo-login-card h2, .nd-oo-login-card h3, .nd-oo-login-card h4 { white-space: nowrap !important; font-size: 16px !important; margin-bottom: 8px !important; }',
'.nd-oo-login-card label { font-size: 12.5px !important; margin-bottom: 3px !important; }',
'.nd-oo-login-card input:not([type="submit"]):not([type="button"]) { width: 100% !important; min-width: 100% !important; height: 36px !important; padding: 0 12px !important; margin-bottom: 10px !important; font-size: 14px !important; }',
'.nd-oo-login-card button, .nd-oo-login-card input[type="submit"], .nd-oo-login-card .v-btn, .nd-oo-login-card .nd-oo-login-submit-btn { display: flex !important; align-items: center !important; justify-content: center !important; width: 78% !important; min-width: 78% !important; max-width: 78% !important; height: 38px !important; min-height: 38px !important; max-height: 38px !important; margin: 14px auto 0 auto !important; padding: 0 20px !important; font-size: 16px !important; font-weight: 600 !important; text-align: center !important; border-radius: 10px !important; }',
/* 11. Страница "Профиль" (/org/profile) — поля и компактный аккордеон */
'.profile-container h1 { font-size: 13px !important; line-height: 1.25 !important; font-weight: 700 !important; margin: 4px 0 8px 0 !important; }',
'.profile-container .btn-top-links, .nd-prof-btn-row { display: flex !important; flex-direction: row !important; align-items: center !important; gap: 8px !important; width: 100% !important; margin: 4px 0 8px 0 !important; padding: 0 !important; }',
'.profile-container .btn-top-links > a, .profile-container .btn-top-links > button, .nd-prof-btn-row > * { flex: 1 1 0 !important; width: 48% !important; max-width: 50% !important; height: 32px !important; min-height: 32px !important; max-height: 32px !important; padding: 0 8px !important; margin: 0 !important; font-size: 12px !important; display: inline-flex !important; align-items: center !important; justify-content: center !important; border-radius: 6px !important; }',
'.profile-container .org3 .panel, .org3.program_entry .panel, .accordion-group, .nd-acc-card-compact { margin: 0 0 5px 0 !important; border-radius: 8px !important; border: 1px solid #e2e8f0 !important; background: #ffffff !important; overflow: hidden !important; }',
'.profile-container .org3 .panel-heading, .org3.program_entry .panel-heading, .accordion-heading .accordion-toggle, .nd-acc-head-compact { display: flex !important; align-items: center !important; justify-content: space-between !important; min-height: 32px !important; height: 32px !important; max-height: 32px !important; padding: 0 10px !important; margin: 0 !important; font-size: 12.5px !important; font-weight: 600 !important; line-height: 1.15 !important; }',
'.profile-container .org3 .panel-body, .org3.program_entry .panel-body, .accordion-inner { padding: 8px 10px !important; }',
'dl.dl-horizontal.org2 { display: block !important; width: 100% !important; max-width: 100% !important; margin: 0 !important; padding: 0 !important; }',
'dl.dl-horizontal.org2 h3 { font-size: 13px !important; font-weight: 700 !important; margin: 8px 0 4px 0 !important; padding-bottom: 2px !important; border-bottom: 1px solid #cbd5e1 !important; }',
'dl.dl-horizontal.org2 dt { float: none !important; width: 100% !important; max-width: 100% !important; text-align: left !important; white-space: normal !important; overflow: visible !important; text-overflow: clip !important; font-size: 11.5px !important; font-weight: 600 !important; line-height: 1.25 !important; color: #64748b !important; margin: 6px 0 2px 0 !important; padding: 0 !important; }',
'dl.dl-horizontal.org2 dd { float: none !important; width: 100% !important; max-width: 100% !important; margin-left: 0 !important; margin-right: 0 !important; margin-bottom: 0 !important; padding: 0 0 6px 0 !important; border-bottom: 1px solid #f1f5f9 !important; font-size: 12.5px !important; line-height: 1.32 !important; color: #0f172a !important; text-align: left !important; white-space: normal !important; word-break: normal !important; overflow-wrap: break-word !important; }',
'dl.dl-horizontal.org2 dd img { max-width: 100% !important; height: auto !important; border-radius: 6px !important; margin-top: 4px !important; }',
'dl.dl-horizontal.org2 dt.nd-dt-inline { display: inline-block !important; width: auto !important; max-width: none !important; margin: 4px 6px 4px 0 !important; padding: 0 !important; vertical-align: baseline !important; }',
'dl.dl-horizontal.org2 dd.nd-dd-inline { display: inline-block !important; width: auto !important; max-width: none !important; margin: 4px 0 !important; padding: 0 !important; border-bottom: none !important; vertical-align: baseline !important; }',
'dl.dl-horizontal.org2 dd.nd-dd-inline::after { content: ""; display: block !important; width: 100% !important; border-bottom: 1px solid #f1f5f9 !important; padding-bottom: 4px !important; }',
/* 12. Кнопка "Наверх" */
'.nd-scroll-top-btn, .nd-scroll-top-btn button, .nd-scroll-top-btn a { width: 36px !important; height: 36px !important; min-width: 36px !important; min-height: 36px !important; max-width: 36px !important; max-height: 36px !important; border-radius: 50% !important; padding: 0 !important; margin: 0 !important; display: flex !important; align-items: center !important; justify-content: center !important; box-shadow: 0 3px 10px rgba(0, 0, 0, 0.28) !important; overflow: hidden !important; }',
'.nd-scroll-top-btn svg, .nd-scroll-top-btn img { width: 16px !important; height: 16px !important; max-width: 16px !important; max-height: 16px !important; }'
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
if (ancestors.indexOf(cur) !== -1) return cur;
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
if (count >= minChildren && count <= maxChildren) return parent;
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
if (el.parentElement) el.parentElement.classList.add('nd-header-fixed');
if (block) block.classList.add('nd-header-root');
}
});
// 2. Направления деятельности
var elArt = null, elSport = null;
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
var certsGrid = null, elCert1 = null, elCert2 = null;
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
var btnKarto = null, btnMap = null;
document.querySelectorAll('a, button').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').toLowerCase().trim();
if (t.indexOf('в картотеке') !== -1 && t.length < 30) btnKarto = el;
if (t.indexOf('на карте') !== -1 && t.length < 25) btnMap = el;
});
var searchInput = null;
document.querySelectorAll('input').forEach(function(inp) {
var ph = (inp.getAttribute('placeholder') || '').toLowerCase();
if (ph.indexOf('начните вводить') !== -1 || ph.indexOf('программ') !== -1) searchInput = inp;
});
if (searchInput) searchInput.classList.add('nd-search-input-field');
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
if (inputCell && inputCell.parentElement === btnsRow) inputCell.classList.add('nd-search-input-cell');
} else {
btnsRow.classList.add('nd-search-btns-row');
}
}
}
var searchBox = (searchInput && btnKarto) ? findCommonAncestor(searchInput, btnKarto) : null;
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
if (cur.parentElement) cur.parentElement.classList.add('nd-home-flex-col');
cur.classList.add('nd-search-top-order');
cur = cur.parentElement;
}
}
}
}
// 7. Модальное окно "Личный кабинет / Вход через ГИС ЕЛК" (#loginForm)
var loginModal = document.getElementById('loginForm');
if (loginModal) {
if (loginModal.parentElement && loginModal.parentElement !== document.body) {
document.body.appendChild(loginModal);
}
var closeBtns = loginModal.querySelectorAll('.close, [data-dismiss="modal"]');
for (var i = 0; i < closeBtns.length; i++) {
if (closeBtns[i].dataset.ndBound !== '1') {
closeBtns[i].dataset.ndBound = '1';
closeBtns[i].addEventListener('click', function(e) {
e.preventDefault();
loginModal.classList.remove('in', 'show', 'nd-modal-open');
loginModal.classList.add('hide');
loginModal.style.display = 'none';
document.querySelectorAll('.modal-backdrop').forEach(function(b) { b.remove(); });
}, true);
}
}
if (loginModal.dataset.ndBgBound !== '1') {
loginModal.dataset.ndBgBound = '1';
loginModal.addEventListener('click', function(e) {
if (e.target === loginModal) {
loginModal.classList.remove('in', 'show', 'nd-modal-open');
loginModal.classList.add('hide');
loginModal.style.display = 'none';
document.querySelectorAll('.modal-backdrop').forEach(function(b) { b.remove(); });
}
});
}
}
document.querySelectorAll('a, button').forEach(function(el) {
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
var href = el.getAttribute('href') || '';
var target = el.getAttribute('data-target') || '';
if ((t === 'Войти' || href === '#loginForm' || target === '#loginForm') && !el.closest('#loginForm') && !el.closest('.nd-oo-login-card') && el.dataset.ndLoginV79 !== '1') {
el.dataset.ndLoginV79 = '1';
el.addEventListener('click', function(e) {
var lf = document.getElementById('loginForm');
if (lf) {
e.preventDefault();
e.stopPropagation();
if (lf.parentElement !== document.body) {
document.body.appendChild(lf);
}
lf.classList.remove('hide');
lf.classList.add('in', 'show', 'nd-modal-open');
lf.style.setProperty('display', 'block', 'important');
lf.style.setProperty('visibility', 'visible', 'important');
lf.style.setProperty('opacity', '1', 'important');
}
}, true);
}
});
// 8. Страница "Вход в систему" (/Account/Login)
document.querySelectorAll('h1, h2, h3, h4, div, p, span').forEach(function(el) {
if (el.closest('header') || el.closest('nav') || el.closest('footer')) return;
var t = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (t === 'Вход в систему') {
var box = el.parentElement;
while (box && !isRootOrUnsafe(box) && box.querySelectorAll('input').length < 2) {
box = box.parentElement;
}
if (box && !isRootOrUnsafe(box) && !box.querySelector('header, nav, footer, .nd-footer-root')) {
box.classList.add('nd-oo-login-card');
document.querySelectorAll('.nd-search-hero-box').forEach(function(sb) {
sb.style.setProperty('display', 'none', 'important');
});
}
}
});
// 9. Страница "Профиль" (/org/profile) — короткие поля в 1 строку, длинные на 100% ширины
var dts = document.querySelectorAll('dl.dl-horizontal.org2 > dt');
for (var k = 0; k < dts.length; k++) {
var dt = dts[k];
var dd = dt.nextElementSibling;
if (!dd || dd.tagName !== 'DD') continue;
var dtTxt = (dt.textContent || '').replace(/\s+/g, ' ').trim();
var ddTxt = (dd.textContent || '').replace(/\s+/g, ' ').trim();
var hasMedia = dd.querySelector('img, table, ul, ol');
if (!hasMedia && dtTxt.length <= 22 && ddTxt.length > 0 && ddTxt.length <= 24 && ddTxt.indexOf('\n') === -1) {
dt.classList.add('nd-dt-inline');
dd.classList.add('nd-dd-inline');
} else {
dt.classList.remove('nd-dt-inline');
dd.classList.remove('nd-dd-inline');
}
}
// 10. Скрытие лишних блоков .docx и скрытие поиска на внутренних страницах
document.querySelectorAll('a').forEach(function(a) {
var t = (a.textContent || '').trim();
if (t.indexOf('.docx') !== -1 || t.indexOf('Инструкция по') !== -1) {
var box = a.parentElement;
while (box && box.parentElement && !isRootOrUnsafe(box.parentElement) && !box.parentElement.querySelector('table, .nd-breadcrumb-row, .nd-grid-3') && box.parentElement.offsetHeight < 500) {
box = box.parentElement;
}
if (box && !isRootOrUnsafe(box)) box.classList.add('nd-hidden-docs');
}
});
var path = window.location.pathname.toLowerCase();
var isHome = (path === '/' || path === '/home' || path === '/home/index');
if (!isHome && (document.querySelector('.breadcrumb, .nd-breadcrumb-row') || document.querySelector('.dataTables_wrapper') || path.indexOf('/acc') !== -1 || path.indexOf('/org') !== -1 || path.indexOf('/login') !== -1)) {
document.querySelectorAll('.nd-search-hero-box').forEach(function(sb) {
sb.style.setProperty('display', 'none', 'important');
});
}
// 11. Плитки в Личном кабинете
if (path.indexOf('/acc') !== -1) {
var cabinetTiles = ['Профиль', 'Дети', 'Сертификаты', 'Заявки', 'Избранное', 'Инвентаризация', 'Мои программы', 'Журналы ДО'];
cabinetTiles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.trim() === title) {
if (el.closest('header') || el.closest('nav')) return;
var grid = findGridContainer(el, 2, 20);
if (grid) grid.classList.add('nd-grid-3');
}
});
});
}
// 12. Подвал
var elCopy = null, elMail1 = null;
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
}
adaptNavigatorLayout();
setTimeout(adaptNavigatorLayout, 400);
setTimeout(adaptNavigatorLayout, 1200);
if (!window._ndObserverAttached) {
window._ndObserverAttached = true;
var timer = null;
var observer = new MutationObserver(function() {
clearTimeout(timer);
timer = setTimeout(adaptNavigatorLayout, 250);
});
observer.observe(document.body, { childList: true, subtree: true });
}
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