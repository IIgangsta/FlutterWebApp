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
  // 1. Настройка viewport
  var meta = document.querySelector('meta[name="viewport"]');
  if (!meta) {
    meta = document.createElement('meta');
    meta.name = 'viewport';
    document.head.appendChild(meta);
  }
  meta.setAttribute('content', 'width=device-width, initial-scale=1.0, maximum-scale=5.0, user-scalable=yes');

  // 2. Внедрение точечных стилей для dop.edu.orb.ru
  var styleId = 'navigator-do-mobile-fix-v2';
  var oldStyle = document.getElementById('navigator-do-mobile-fix');
  if (oldStyle) oldStyle.remove();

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

      /* Исправление обрезанной левой части шапки */
      header, .header, nav, .navbar {
        padding-left: 8px !important;
        padding-right: 8px !important;
        margin-left: 0 !important;
        margin-right: 0 !important;
        width: 100% !important;
        max-width: 100vw !important;
      }
      header *, .header * {
        margin-left: 0 !important;
      }
      header a, .header a, .logo, [class*="logo"] {
        max-width: 75vw !important;
        font-size: 11px !important;
        line-height: 1.2 !important;
        white-space: normal !important;
        word-break: normal !important;
      }

      /* Контейнеры */
      body > div, #app, #root, .wrapper, .container, .container-fluid,
      main, section, article, aside {
        min-width: 0 !important;
        max-width: 100% !important;
        padding-left: 10px !important;
        padding-right: 10px !important;
      }

      /* Таблицы (Дети, Сертификаты, Заявки): нормальная ширина столбцов + горизонтальный скролл */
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
        padding: 8px 10px !important;
        font-size: 13px !important;
      }

      /* Кнопки над таблицами (Добавить учащегося / Предоставить доступ) */
      .btn-group, [class*="actions"], [class*="buttons"], .row {
        display: flex !important;
        flex-wrap: wrap !important;
        gap: 8px !important;
      }
      button, .btn, a.btn, [role="button"] {
        max-width: 100% !important;
        white-space: normal !important;
        height: auto !important;
        min-height: 38px !important;
        font-size: 13px !important;
        padding: 8px 12px !important;
      }

      /* Поля ввода */
      input:not([type="checkbox"]):not([type="radio"]),
      select,
      textarea {
        max-width: 100% !important;
        font-size: 16px !important;
      }

      /* Компактные информационные блоки на главной ("Что такое сертификат?" и др.) */
      [class*="cert"], [class*="info-card"], [class*="banner"] {
        padding: 12px !important;
        min-height: auto !important;
      }
      [class*="cert"] img, [class*="info-card"] img {
        max-width: 70px !important;
        max-height: 70px !important;
        object-fit: contain !important;
      }

      /* Скрываем громоздкие карточки направлений на главной, чтобы не мешали */
      a[href*="/directivities/"], [class*="direction-card"], [class*="directivity"] {
        display: none !important;
      }

      /* Панель быстрого доступа в личном кабинете */
      #custom-parent-quick-nav {
        display: flex;
        flex-wrap: wrap;
        gap: 6px;
        background: #eef4ff;
        padding: 8px;
        border-radius: 10px;
        margin: 8px 0 12px 0;
        border: 1px solid #cfe0fc;
      }
      #custom-parent-quick-nav a {
        flex: 1 1 calc(33.33% - 6px);
        text-align: center;
        background: #ffffff;
        color: #1a56db;
        border: 1px solid #d1e0ff;
        border-radius: 8px;
padding: 7px 4px;
font-size: 12px;
font-weight: 600;
text-decoration: none;
box-shadow: 0 1px 2px rgba(0,0,0,0.04);
}
#custom-parent-quick-nav a.active {
background: #1a56db;
color: #ffffff;
}
img, video, svg, iframe {
max-width: 100% !important;
height: auto !important;
}
`;
document.head.appendChild(style);
}
// 3. Выводим разделы профиля родителя прямо на экран (быстрая панель + компактная сетка 3 в ряд)
var isLoggedIn = window.location.pathname.indexOf('/acc') !== -1 ||
window.location.pathname.indexOf('/parent') !== -1 ||
document.querySelector('a[href*="/parent/children"], a[href*="/acc/index"]');
if (isLoggedIn && !document.getElementById('custom-parent-quick-nav')) {
var mainContainer = document.querySelector('main') || document.querySelector('.container') || document.body;
if (mainContainer) {
var nav = document.createElement('div');
nav.id = 'custom-parent-quick-nav';
var links = [
{ title: 'Кабинет', url: '/acc/index' },
{ title: 'Профиль', url: '/acc/profile' },
{ title: 'Дети', url: '/parent/children' },
{ title: 'Сертификаты', url: '/parent/certificates' },
{ title: 'Заявки', url: '/parent/applications' },
{ title: 'Избранное', url: '/parent/favorites' }
];
var currentPath = window.location.pathname;
links.forEach(function(item) {
var a = document.createElement('a');
a.href = item.url;
a.textContent = item.title;
if (currentPath.indexOf(item.url) !== -1) {
a.className = 'active';
}
nav.appendChild(a);
});
mainContainer.insertBefore(nav, mainContainer.firstChild);
}
}
// 4. Компактная сетка плиток в Личном кабинете (3 плитки в ряд вместо 1 огромной)
if (window.location.pathname.indexOf('/acc/index') !== -1) {
var tiles = document.querySelectorAll('a[href*="/acc/"], a[href*="/parent/"]');
tiles.forEach(function(tile) {
if (tile.closest('#custom-parent-quick-nav') || tile.closest('header') || tile.closest('nav')) return;
var card = tile.closest('div[class*="col"], div[class*="card"], div[class*="item"]') || tile;
if (card && card.parentElement) {
card.parentElement.style.display = 'grid';
card.parentElement.style.gridTemplateColumns = 'repeat(3, 1fr)';
card.parentElement.style.gap = '8px';
card.style.width = '100%';
card.style.maxWidth = '100%';
card.style.minHeight = '85px';
card.style.padding = '8px 4px';
card.style.margin = '0';
card.style.display = 'flex';
card.style.flexDirection = 'column';
card.style.alignItems = 'center';
card.style.justifyContent = 'center';
card.style.textAlign = 'center';
card.style.fontSize = '11px';
}
});
}
// 5. Компактные блоки "Наши контакты", "Часто задаваемые вопросы", "Информация..." по 3 в ряд
var infoLinks = document.querySelectorAll('a[href*="/contacts"], a[href*="/faq"], a[href*="/info"]');
infoLinks.forEach(function(link) {
var box = link.closest('div');
if (box && box.parentElement && box.parentElement.children.length >= 2) {
box.parentElement.style.display = 'grid';
box.parentElement.style.gridTemplateColumns = 'repeat(3, 1fr)';
box.parentElement.style.gap = '6px';
box.style.padding = '8px 4px';
box.style.margin = '0';
box.style.fontSize = '11px';
box.style.minHeight = '70px';
}
});
})();
''');
} catch (_) {}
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
} catch (_) {}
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