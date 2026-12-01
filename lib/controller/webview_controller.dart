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

  // 2. Базовый CSS для мобильной адаптации dop.edu.orb.ru
  var styleId = 'navigator-do-mobile-fix-v3';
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

      /* Убираем вылезание контейнеров за пределы экрана */
      body > div, #app, #root, main, section {
        max-width: 100vw !important;
        min-width: 0 !important;
      }

      /* Исправляем обрезанную шапку */
      header, nav {
        width: 100vw !important;
        max-width: 100vw !important;
        padding-left: 10px !important;
        padding-right: 10px !important;
        margin-left: 0 !important;
        left: 0 !important;
      }

      /* Таблицы (Дети, Сертификаты, Заявки): запрещаем перенос по одной букве и даём скролл */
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

      /* Кнопки над таблицами и в формах */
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

      /* Стили для компактных сеток, которые мы назначаем через JS */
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
        padding: 8px 4px !important;
        min-height: 75px !important;
        height: auto !important;
        display: flex !important;
        flex-direction: column !important;
        align-items: center !important;
        justify-content: center !important;
        text-align: center !important;
        font-size: 11px !important;
        line-height: 1.2 !important;
        word-break: break-word !important;
      }
      .nd-grid-3 > * img, .nd-grid-3 > * svg {
        max-width: 28px !important;
        max-height: 28px !important;
        margin-bottom: 4px !important;
      }

      /* Компактные карточки сертификатов */
      .nd-cert-compact {
        padding: 10px 12px !important;
        min-height: auto !important;
        height: auto !important;
        margin-bottom: 8px !important;
        display: flex !important;
        flex-direction: row !important;
        align-items: center !important;
        justify-content: space-between !important;
      }
      .nd-cert-compact img {
        max-width: 55px !important;
        max-height: 55px !important;
        position: static !important;
        flex-shrink: 0 !important;
      }
    `;
    document.head.appendChild(style);
  }

  // 3. Функция точечной перестройки блоков по их реальному тексту
  function adaptNavigatorLayout() {
    // А. Лечим левую часть шапки ("Оренбургская область...")
    var allElements = document.querySelectorAll('header div, header a, header span, nav div, nav a, nav span');
    allElements.forEach(function(el) {
if (el.textContent && el.textContent.indexOf('Оренбургская область') !== -1 && el.textContent.length < 120) {
var cur = el;
while (cur && cur.tagName !== 'BODY') {
cur.style.marginLeft = '0px';
cur.style.left = '0px';
cur.style.transform = 'none';
cur.style.maxWidth = '100%';
if (cur.tagName === 'HEADER' || cur.tagName === 'NAV') break;
cur = cur.parentElement;
}
el.style.fontSize = '11px';
el.style.lineHeight = '1.15';
el.style.whiteSpace = 'normal';
el.style.maxWidth = '210px';
}
});
// Б. Компактные карточки "Что такое сертификат?", "Как получить сертификат?", "На что использовать сертификат?"
var certTitles = ['Что такое сертификат?', 'Как получить сертификат?', 'На что использовать сертификат?'];
certTitles.forEach(function(title) {
document.querySelectorAll('a, div').forEach(function(el) {
if (el.textContent && el.textContent.trim() === title) {
var card = el.closest('a') || el.parentElement;
if (card && !card.classList.contains('nd-cert-compact') && card.offsetHeight > 90) {
card.classList.add('nd-cert-compact');
}
}
});
});
// В. Блоки направлений (Художественная, Физкультурно-спортивная и др.) -> 3 в ряд
var dirTitles = ['Художественная', 'Физкультурно-спортивная', 'Техническая', 'Естественнонаучная', 'Туристско-краеведческая', 'Социально-гуманитарное'];
dirTitles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.trim() === title) {
var card = el.closest('a') || el.closest('div[class]');
if (card && card.parentElement && card.parentElement.children.length >= 4) {
card.parentElement.classList.add('nd-grid-3');
}
}
});
});
// Г. Блоки "Наши контакты", "Часто задаваемые вопросы", "Информация о работе..." -> 3 в ряд
var infoTitles = ['Наши контакты', 'Часто задаваемые вопросы', 'Информация о работе навигатора дополнительного образования'];
infoTitles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 100) {
var card = el.closest('a') || el.parentElement;
if (card && card.parentElement && card.parentElement.children.length === 3) {
card.parentElement.classList.add('nd-grid-3');
}
}
});
});
// Д. Плитки в Личном кабинете ("Профиль", "Дети", "Сертификаты", "Заявки" и др.) -> 3 в ряд
if (window.location.pathname.indexOf('/acc') !== -1) {
var cabinetTiles = ['Профиль', 'Дети', 'Сертификаты', 'Заявки', 'Избранное', 'Инвентаризация', 'Мои программы', 'Журналы ДО'];
cabinetTiles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.trim() === title) {
var card = el.closest('a') || el.parentElement;
if (card && card.parentElement && card.parentElement.children.length >= 2) {
// Проверяем, что это не выпадающее меню в шапке
if (!card.closest('header') && !card.closest('nav')) {
card.parentElement.classList.add('nd-grid-3');
}
}
}
});
});
}
// Е. Кнопки над таблицами ("Добавить учащегося", "Предоставить доступ") -> перенос строк
document.querySelectorAll('a, button').forEach(function(btn) {
if (btn.textContent && (btn.textContent.indexOf('Добавить учащегося') !== -1 || btn.textContent.indexOf('Предоставить доступ') !== -1)) {
if (btn.parentElement) {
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
// 4. Следим за динамической сменой страниц внутри SPA-сайта
if (!window._ndObserverAttached) {
window.ndObserverAttached = true;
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