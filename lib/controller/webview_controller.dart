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
      await controller.runJavaScript('''
(function() {
  var meta = document.querySelector('meta[name="viewport"]');
  if (!meta) {
    meta = document.createElement('meta');
    meta.name = 'viewport';
    document.head.appendChild(meta);
  }
  meta.setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes');

  var styleId = 'navigator-do-mobile-fix-v6';
  ['navigator-do-mobile-fix-v4', 'navigator-do-mobile-fix-v5'].forEach(function(id) {
    var old = document.getElementById(id);
    if (old) old.remove();
  });

  if (!document.getElementById(styleId)) {
    var style = document.createElement('style');
    style.id = styleId;
    style.textContent = `
      html, body {
        max-width: 100vw !important;
        overflow-x: hidden !important;
        -webkit-text-size-adjust: 100% !important;
      }

      *, *::before, *::after {
        box-sizing: border-box !important;
      }

      /* 1. Исправление обрезанной шапки */
      header, nav, .header, .navbar {
        width: 100% !important;
        max-width: 100vw !important;
        padding: 6px 10px !important;
        min-height: 48px !important;
        height: auto !important;
        margin: 0 !important;
        left: 0 !important;
        right: 0 !important;
        transform: none !important;
      }
      header > *, nav > * {
        max-width: 100% !important;
        margin-left: 0 !important;
        padding-left: 0 !important;
        left: 0 !important;
        transform: none !important;
      }
      header img, nav img {
        max-height: 28px !important;
        width: auto !important;
      }
      .nd-header-fixed {
        display: flex !important;
        align-items: center !important;
        justify-content: space-between !important;
        flex-wrap: nowrap !important;
        width: 100% !important;
        gap: 8px !important;
      }
      .nd-header-title-wrap {
        position: static !important;
        transform: none !important;
        margin: 0 !important;
        padding: 0 !important;
        width: auto !important;
        max-width: calc(100vw - 64px) !important;
        flex: 1 1 auto !important;
        text-align: left !important;
      }
      .nd-header-title-wrap * {
        position: static !important;
        transform: none !important;
        margin-left: 0 !important;
        padding-left: 0 !important;
        font-size: 10.5px !important;
        line-height: 1.2 !important;
        white-space: normal !important;
        word-break: normal !important;
        overflow-wrap: break-word !important;
        text-align: left !important;
      }

      /* Таблицы (Дети, Сертификаты, Заявки): без разрыва слов по буквам */
      .dataTables_wrapper, .table-responsive, table {
        display: block !important;
        width: 100% !important;
        max-width: 100% !important;
        overflow-x: auto !important;
        -webkit-overflow-scrolling: touch !important;
      }
      table th, table td {
        white-space: nowrap !important;
        word-break: normal !important;
        overflow-wrap: normal !important;
        padding: 8px 10px !important;
        font-size: 13px !important;
      }

      button, .btn, a.btn, [role="button"] {
        max-width: 100% !important;
        white-space: normal !important;
        height: auto !important;
        font-size: 13px !important;
      }

      input:not([type="checkbox"]):not([type="radio"]),
      select,
      textarea {
        max-width: 100% !important;
        font-size: 16px !important;
      }

      /* Сетка 3 в ряд (контакты, плитки кабинета) */
      .nd-grid-3 {
        display: grid !important;
        grid-template-columns: repeat(3, 1fr) !important;
        gap: 6px !important;
        width: 100% !important;
      }
      .nd-grid-3 > * {
        width: 100% !important;
        max-width: 100% !important;
        min-width: 0 !important;
        margin: 0 !important;
        padding: 6px 4px !important;
        min-height: 56px !important;
        height: auto !important;
        display: flex !important;
        flex-direction: column !important;
        align-items: center !important;
        justify-content: center !important;
        text-align: center !important;
      }
      .nd-grid-3 * {
        font-size: 10px !important;
        line-height: 1.15 !important;
        word-break: normal !important;
        overflow-wrap: break-word !important;
        hyphens: auto !important;
      }
      .nd-grid-3 > * img, .nd-grid-3 > * svg {
        max-width: 22px !important;
        max-height: 22px !important;
        margin-bottom: 3px !important;
      }

      /* 2. Направления деятельности: 3 в ряд */
      .nd-grid-3-dirs {
        display: grid !important;
        grid-template-columns: repeat(3, 1fr) !important;
        gap: 6px !important;
        width: 100% !important;
      }
      .nd-grid-3-dirs > * {
        width: 100% !important;
        max-width: 100% !important;
        min-width: 0 !important;
        margin: 0 !important;
        height: 76px !important;
        min-height: 76px !important;
        max-height: 76px !important;
        padding: 6px !important;
        overflow: hidden !important;
        border-radius: 10px !important;
        position: relative !important;
        display: flex !important;
        align-items: flex-end !important;
      }
      .nd-grid-3-dirs > * img {
        position: absolute !important;
        inset: 0 !important;
        width: 100% !important;
        height: 100% !important;
        object-fit: cover !important;
        z-index: 0 !important;
      }
      .nd-grid-3-dirs > * * {
        position: relative !important;
        z-index: 1 !important;
        font-size: 9.5px !important;
        line-height: 1.15 !important;
        word-break: normal !important;
        overflow-wrap: break-word !important;
        hyphens: auto !important;
        margin: 0 !important;
      }

      /* 3. Карточки "Что такое / Как получить / На что использовать сертификат": 3 в ряд */
      .nd-grid-3-certs {
        display: grid !important;
        grid-template-columns: repeat(3, 1fr) !important;
        gap: 6px !important;
        width: 100% !important;
      }
      .nd-grid-3-certs > * {
        width: 100% !important;
        max-width: 100% !important;
        min-width: 0 !important;
        margin: 0 !important;
        padding: 8px 6px !important;
        min-height: 92px !important;
        height: auto !important;
        border-radius: 12px !important;
        display: flex !important;
        flex-direction: column !important;
        justify-content: space-between !important;
        align-items: flex-start !important;
        overflow: hidden !important;
        position: relative !important;
      }
      .nd-grid-3-certs > * img,
      .nd-grid-3-certs > * svg {
        max-width: 34px !important;
        max-height: 34px !important;
        width: auto !important;
        height: auto !important;
        position: static !important;
        align-self: flex-end !important;
        margin-top: 4px !important;
      }
      .nd-grid-3-certs > * * {
        position: static !important;
        font-size: 10px !important;
        line-height: 1.15 !important;
        margin: 0 !important;
        padding: 0 !important;
        word-break: normal !important;
        overflow-wrap: break-word !important;
      }

      /* 4. Компактный синий баннер "Записаться на программу" */
      .nd-banner-compact {
        padding: 14px 16px !important;
        min-height: auto !important;
        height: auto !important;
        border-radius: 14px !important;
        margin-bottom: 10px !important;
        display: flex !important;
        flex-direction: column !important;
        align-items: flex-start !important;
        justify-content: center !important;
        gap: 10px !important;
      }
      .nd-banner-compact h1,
      .nd-banner-compact h2,
      .nd-banner-compact h3,
      .nd-banner-compact p,
      .nd-banner-compact div,
      .nd-banner-compact span {
        font-size: 15px !important;
        line-height: 1.25 !important;
        margin: 0 !important;
        padding: 0 !important;
        max-width: 100% !important;
      }
      .nd-banner-compact a,
      .nd-banner-compact button {
        padding: 7px 16px !important;
        font-size: 12.5px !important;
        border-radius: 8px !important;
        margin: 0 !important;
        min-height: 0 !important;
      }
    `;
    document.head.appendChild(style);
  }

  function isRootOrUnsafe(el) {
    if (!el) return true;
    var tag = el.tagName;
    if (tag === 'BODY' || tag === 'HTML' || tag === 'MAIN' || tag === 'HEADER' || tag === 'NAV' || tag === 'FOOTER') return true;
    if (el.id === 'app' || el.id === 'root' || el.id === '__nuxt' || el.id === '__next') return true;
    if (el.offsetHeight > 1200) return true;
    return false;
  }

  function findGridContainer(el, minChildren, maxChildren) {
    var cur = el.closest('a') || el.parentElement;
    for (var i = 0; i < 4 && cur; i++) {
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

  function adaptNavigatorLayout() {
    // 1. Шапка ("ОРЕНБУРГСКАЯ ОБЛАСТЬ...")
    var header = document.querySelector('header') || document.querySelector('nav');
    if (header) {
      header.querySelectorAll('div, a, span, p').forEach(function(el) {
        var txt = (el.textContent || '').toUpperCase();
        if (txt.indexOf('ОРЕНБУРГСКАЯ') !== -1 && txt.length < 150) {
          var block = el;
          while (block.parentElement && block.parentElement !== header && block.parentElement.offsetWidth < window.innerWidth * 0.85) {
            block = block.parentElement;
          }
          block.classList.add('nd-header-title-wrap');
          if (block.parentElement) {
            block.parentElement.classList.add('nd-header-fixed');
          }
        }
      });
    }

    // 2. Синий баннер "Записаться на программу дополнительного образования"
    document.querySelectorAll('div, section, a').forEach(function(el) {
      var txt = (el.textContent || '').trim();
      if (txt.indexOf('Записаться на программу дополнительного образования') !== -1 && txt.length < 120) {
        var box = el;
        for (var i = 0; i < 4 && box; i++) {
          if (!isRootOrUnsafe(box) && box.offsetHeight >= 150 && box.offsetHeight <= 480 && box.querySelector('a, button')) {
            box.classList.add('nd-banner-compact');
            break;
          }
          box = box.parentElement;
        }
      }
    });

    // 3. Карточки сертификатов -> 3 в ряд
    var certTitles = ['Что такое сертификат', 'Как получить сертификат', 'На что использовать сертификат'];
    certTitles.forEach(function(title) {
      document.querySelectorAll('a, div, h2, h3, p, span').forEach(function(el) {
        if (el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 80) {
          var grid = findGridContainer(el, 3, 4);
          if (grid) {
            grid.classList.add('nd-grid-3-certs');
          }
        }
      });
    });

    // 4. Карточки направлений деятельности -> 3 в ряд
    var dirTitles = ['Художественная', 'Физкультурно-спортивная', 'Техническая', 'Естественнонаучная', 'Туристско-краеведческая', 'Социально-гуманитарная'];
    dirTitles.forEach(function(title) {
      document.querySelectorAll('a, div, span, p, h3, h4').forEach(function(el) {
        if (el.textContent && el.textContent.trim() === title) {
          var grid = findGridContainer(el, 4, 10);
          if (grid) {
            grid.classList.remove('nd-grid-2-dirs');
            grid.classList.add('nd-grid-3-dirs');
          }
        }
      });
    });

    // 5. Блоки "Наши контакты", "Часто задаваемые вопросы", "Информация..." -> 3 в ряд
    var infoTitles = ['Наши контакты', 'Часто задаваемые вопросы', 'Информация о работе навигатора'];
    infoTitles.forEach(function(title) {
      document.querySelectorAll('a, div, span').forEach(function(el) {
        if (el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 100) {
          var grid = findGridContainer(el, 3, 3);
          if (grid) {
            grid.classList.add('nd-grid-3');
          }
        }
      });
    });

    // 6. Плитки в Личном кабинете -> 3 в ряд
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

    // 7. Кнопки над таблицами ("Добавить учащегося", "Предоставить доступ")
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

  adaptNavigatorLayout();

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
        .listen((List<ConnectivityResult> results) {
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      if (isOnline && !hasInternetConnection.value) {
        retryConnection();
      }
    });
  }

  Future<void> _updateHistoryState() async {
    canGoBackHistory.value = await webViewController.canGoBack();
    canGoForwardHistory.value = await webViewController.canGoForward();
  }

  Future<void> retryConnection() async {
    hasInternetConnection.value = true;
    loadingPercentage.value = 0;
    isLoading.value = true;
    await webViewController.reload();
  }

  Future<void> pullToRefresh() async {
    hasInternetConnection.value = true;
    await webViewController.reload();
  }

  Future<void> launchExternalUrl(String targetUrl) async {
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

  Future<bool> canGoBack() async => await webViewController.canGoBack();

  Future<void> goBack() async {
    if (await canGoBack()) {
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

  Future<void> shareCurrentUrl() async {
    final urlToShare = currentUrl.value.isNotEmpty ? currentUrl.value : url;
    final title =
        currentTitle.value.isNotEmpty ? currentTitle.value : AppConfig.appName;
    await Share.share(urlToShare, subject: title);
  }

  Future<void> copyCurrentUrl() async {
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

  Future<void> openInExternalBrowser() async {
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
