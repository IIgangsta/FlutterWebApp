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

  var styleId = 'navigator-do-mobile-fix-v18';
  [
    'navigator-do-mobile-fix-v4',
    'navigator-do-mobile-fix-v5',
    'navigator-do-mobile-fix-v6',
    'navigator-do-mobile-fix-v7',
    'navigator-do-mobile-fix-v8',
    'navigator-do-mobile-fix-v9',
    'navigator-do-mobile-fix-v10',
    'navigator-do-mobile-fix-v11',
    'navigator-do-mobile-fix-v12',
    'navigator-do-mobile-fix-v13',
    'navigator-do-mobile-fix-v14',
    'navigator-do-mobile-fix-v15',
    'navigator-do-mobile-fix-v16',
    'navigator-do-mobile-fix-v17'
  ].forEach(function(id) {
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
        margin: 0 !important;
        padding: 0 !important;
        min-height: 100vh !important;
      }

      *, *::before, *::after {
        box-sizing: border-box !important;
      }

      /* 1. Шапка: тонкая, с одинаковыми отступами сверху и снизу */
      header, nav, .header, .navbar, .nd-header-root {
        position: sticky !important;
        top: 0 !important;
        z-index: 999 !important;
        width: 100% !important;
        max-width: 100vw !important;
        padding: 3px 10px !important;
        min-height: 36px !important;
        height: auto !important;
        max-height: none !important;
        margin: 0 !important;
        left: 0 !important;
        right: 0 !important;
        transform: none !important;
        overflow: visible !important;
        display: flex !important;
        align-items: center !important;
      }
      header > *, nav > *, .nd-header-root > * {
        max-width: 100% !important;
        min-height: 0 !important;
        height: auto !important;
        margin: 0 !important;
        padding: 0 !important;
        top: 0 !important;
        left: 0 !important;
        transform: none !important;
      }
      header img, nav img, .nd-header-root img {
        max-height: 22px !important;
        width: auto !important;
        flex-shrink: 0 !important;
      }
      .nd-header-fixed {
        display: flex !important;
        align-items: center !important;
        justify-content: space-between !important;
        flex-wrap: nowrap !important;
        width: 100% !important;
        min-height: 0 !important;
        height: auto !important;
        padding: 0 !important;
        margin: 0 !important;
        gap: 8px !important;
      }
      .nd-header-title-wrap {
        position: static !important;
        transform: none !important;
        margin: 0 !important;
        padding: 0 !important;
        min-height: 0 !important;
        height: auto !important;
        width: auto !important;
        max-width: calc(100vw - 64px) !important;
        flex: 1 1 auto !important;
        text-align: left !important;
        display: flex !important;
        flex-direction: column !important;
        justify-content: center !important;
      }
      .nd-header-title-wrap * {
        position: static !important;
        transform: none !important;
        margin: 0 !important;
        padding: 0 !important;
        min-height: 0 !important;
        height: auto !important;
        font-size: 9px !important;
        line-height: 1.12 !important;
        white-space: normal !important;
        word-break: normal !important;
        overflow-wrap: break-word !important;
        text-align: left !important;
      }

      /* Кнопка бургер-меню (три полоски) */
      header button,
      nav button,
      .nd-header-root button,
      .nd-header-fixed button,
      .navbar-toggler,
      [class*="burger"],
      [class*="menu-btn"],
      [class*="hamburger"] {
        min-width: 34px !important;
min-height: 34px !important;
width: 34px !important;
height: 34px !important;
padding: 4px !important;
margin: 0 !important;
display: inline-flex !important;
align-items: center !important;
justify-content: center !important;
flex-shrink: 0 !important;
}
header button svg,
nav button svg,
.nd-header-root button svg,
.nd-header-fixed button svg,
.navbar-toggler svg,
header button img,
nav button img,
.nd-header-root button img,
.nd-header-fixed button img {
width: 22px !important;
height: 22px !important;
max-width: 22px !important;
max-height: 22px !important;
}
header button span,
nav button span,
.nd-header-root button span,
.nd-header-fixed button span,
header button i,
nav button i,
.nd-header-root button i,
.nd-header-fixed button i {
transform: scale(1.35) !important;
font-size: 20px !important;
}
/* 2. Скрываем направления деятельности, синий баннер "Записаться...", боковое меню новостей и пустые распорки */
.nd-hidden-dirs,
.nd-hidden-block,
.nd-empty-spacer {
display: none !important;
height: 0 !important;
min-height: 0 !important;
margin: 0 !important;
padding: 0 !important;
}
/* 3. Растягиваем контент на весь экран, чтобы внизу не было пустого пространства */
.nd-full-page-shell {
min-height: calc(100vh - 38px) !important;
display: flex !important;
flex-direction: column !important;
justify-content: space-between !important;
}
main > div, .v-main__wrap > div, section, .section, .nd-compact-section {
padding-top: 3px !important;
padding-bottom: 3px !important;
margin-top: 0 !important;
margin-bottom: 6px !important;
}
header + *, nav + *, .nd-header-root + * {
margin-top: 0 !important;
padding-top: 4px !important;
}
.nd-home-sections-host {
display: flex !important;
flex-direction: column !important;
flex: 1 1 auto !important;
justify-content: space-between !important;
gap: 8px !important;
width: 100% !important;
}
/* 4. Верхний блок поиска: поле поиска на всю ширину сверху, кнопки "в картотеке" и "на карте" в 1 строку снизу */
.nd-search-hero-box {
order: -10 !important;
padding: 12px 12px !important;
margin: 0 !important;
min-height: 0 !important;
height: auto !important;
border-radius: 14px !important;
display: flex !important;
flex-direction: column !important;
gap: 10px !important;
width: 100% !important;
}
.nd-search-hero-box * {
min-height: 0 !important;
}
.nd-search-inner-grid {
display: grid !important;
grid-template-columns: repeat(2, minmax(0, 1fr)) !important;
gap: 8px !important;
width: 100% !important;
margin: 0 !important;
padding: 0 !important;
}
.nd-search-input-cell {
grid-column: 1 / -1 !important;
width: 100% !important;
max-width: 100% !important;
margin: 0 !important;
padding: 0 !important;
}
.nd-search-hero-box .v-input,
.nd-search-hero-box .v-input__control,
.nd-search-hero-box .v-input__slot,
.nd-search-hero-box .v-text-field__slot {
min-height: 38px !important;
height: 38px !important;
max-height: 38px !important;
width: 100% !important;
margin: 0 !important;
padding-top: 0 !important;
padding-bottom: 0 !important;
}
.nd-search-hero-box .v-text-field__details {
display: none !important;
}
.nd-search-hero-box input,
input.nd-search-input-field {
height: 38px !important;
min-height: 38px !important;
max-height: 38px !important;
font-size: 11.5px !important;
line-height: 38px !important;
padding: 0 34px 0 12px !important;
border-radius: 10px !important;
margin: 0 !important;
width: 100% !important;
max-width: 100% !important;
text-overflow: ellipsis !important;
}
.nd-search-hero-box input::placeholder,
input.nd-search-input-field::placeholder {
font-size: 11px !important;
opacity: 0.85 !important;
}
.nd-search-hero-box svg,
.nd-search-hero-box img {
max-width: 18px !important;
max-height: 18px !important;
}
/* Кнопки "в картотеке" и "на карте" — в одной строке 2 в ряд */
.nd-search-btns-row {
grid-column: 1 / -1 !important;
display: grid !important;
grid-template-columns: repeat(2, minmax(0, 1fr)) !important;
gap: 8px !important;
width: 100% !important;
margin: 0 !important;
padding: 0 !important;
}
.nd-search-btns-row > *,
.nd-search-btn-item {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
height: 36px !important;
min-height: 36px !important;
max-height: 36px !important;
padding: 4px 8px !important;
margin: 0 !important;
border-radius: 10px !important;
font-size: 12px !important;
line-height: 1.15 !important;
display: inline-flex !important;
align-items: center !important;
justify-content: center !important;
gap: 6px !important;
}
.nd-search-btns-row *,
.nd-search-btn-item * {
font-size: 12px !important;
line-height: 1.15 !important;
margin: 0 !important;
padding: 0 !important;
}
.nd-search-btns-row svg,
.nd-search-btns-row img,
.nd-search-btn-item svg,
.nd-search-btn-item img {
width: 15px !important;
height: 15px !important;
max-width: 15px !important;
max-height: 15px !important;
}
/* 5. Объединённый блок из 6 карточек (3x2): Контакты/Вопросы/Информация + 3 карточки сертификатов /
.nd-unified-cards-grid {
display: grid !important;
grid-template-columns: repeat(3, minmax(0, 1fr)) !important;
gap: 8px !important;
width: 100% !important;
flex: 1 1 auto !important;
align-content: stretch !important;
margin: 0 !important;
padding: 2px 0 !important;
}
.nd-unified-cards-grid > * {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
flex: none !important;
margin: 0 !important;
padding: 10px 7px 8px 7px !important;
min-height: 105px !important;
height: 100% !important;
border-radius: 12px !important;
display: flex !important;
flex-direction: column !important;
justify-content: space-between !important;
align-items: stretch !important;
gap: 6px !important;
overflow: hidden !important;
position: relative !important;
background-position: right 6px bottom 6px !important;
background-size: 28px auto !important;
background-repeat: no-repeat !important;
}
.nd-unified-cards-grid > * > a,
.nd-unified-cards-grid > * > div {
width: 100% !important;
height: 100% !important;
min-height: 85px !important;
margin: 0 !important;
padding: 0 !important;
display: flex !important;
flex-direction: column !important;
justify-content: space-between !important;
align-items: stretch !important;
gap: 4px !important;
position: static !important;
background-position: right bottom !important;
background-size: 28px auto !important;
background-repeat: no-repeat !important;
}
/ Верхние 3 карточки (Контакты / Вопросы / Информация) /
.nd-unified-cards-grid .nd-info-card-item,
.nd-unified-cards-grid .nd-info-card-item > a,
.nd-unified-cards-grid .nd-info-card-item > div {
align-items: center !important;
justify-content: center !important;
text-align: center !important;
}
.nd-unified-cards-grid .nd-info-card-item * {
font-size: 10px !important;
font-weight: 400 !important;
line-height: 1.18 !important;
word-break: normal !important;
overflow-wrap: break-word !important;
hyphens: auto !important;
margin: 0 !important;
padding: 0 !important;
}
.nd-unified-cards-grid .nd-info-card-item img,
.nd-unified-cards-grid .nd-info-card-item svg {
max-width: 18px !important;
max-height: 18px !important;
margin-top: 4px !important;
}
/ Нижние 3 карточки (Сертификаты) */
.nd-unified-cards-grid .nd-cert-text {
position: relative !important;
z-index: 3 !important;
font-size: 10px !important;
line-height: 1.18 !important;
font-weight: 400 !important;
text-align: left !important;
margin: 0 !important;
padding: 0 !important;
width: 100% !important;
max-width: 100% !important;
word-break: normal !important;
overflow-wrap: break-word !important;
order: -1 !important;
}
.nd-unified-cards-grid .nd-cert-icons-row {
display: flex !important;
flex-direction: row !important;
align-items: center !important;
justify-content: flex-end !important;
gap: 4px !important;
width: 100% !important;
min-height: 22px !important;
margin-top: auto !important;
position: static !important;
z-index: 1 !important;
}
.nd-unified-cards-grid .nd-cert-icons-row img,
.nd-unified-cards-grid .nd-cert-icons-row svg {
position: static !important;
inset: auto !important;
transform: none !important;
max-width: 22px !important;
max-height: 22px !important;
width: auto !important;
height: auto !important;
object-fit: contain !important;
margin: 0 !important;
flex-shrink: 1 !important;
}
/* Сетка 3 в ряд для личного кабинета */
.nd-grid-3 {
display: grid !important;
grid-template-columns: repeat(3, minmax(0, 1fr)) !important;
gap: 6px !important;
width: 100% !important;
margin: 0 0 6px 0 !important;
}
.nd-grid-3 > * {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
margin: 0 !important;
padding: 8px 5px !important;
min-height: 70px !important;
display: flex !important;
flex-direction: column !important;
align-items: center !important;
justify-content: center !important;
text-align: center !important;
}
.nd-grid-3 * {
font-size: 10px !important;
font-weight: 400 !important;
line-height: 1.15 !important;
}
/* Адаптация страницы статьи / новости (/blog/item/...) */
.nd-breadcrumb-row {
display: flex !important;
flex-direction: row !important;
flex-wrap: nowrap !important;
align-items: center !important;
gap: 4px !important;
width: 100% !important;
max-width: 100% !important;
padding: 6px 8px !important;
margin: 4px 0 !important;
overflow: hidden !important;
}
.nd-breadcrumb-row * {
font-size: 10px !important;
line-height: 1.15 !important;
margin: 0 !important;
padding: 0 !important;
white-space: nowrap !important;
overflow: hidden !important;
text-overflow: ellipsis !important;
min-width: 0 !important;
}
.nd-article-card {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
margin: 4px 0 !important;
padding: 10px 10px !important;
overflow: hidden !important;
}
.nd-article-card * {
max-width: 100% !important;
word-break: normal !important;
overflow-wrap: break-word !important;
}
.nd-article-card img,
.nd-article-card video,
.nd-article-card iframe {
width: 100% !important;
max-width: 100% !important;
height: auto !important;
max-height: 240px !important;
object-fit: contain !important;
}
.nd-article-meta-row {
display: flex !important;
flex-direction: row !important;
flex-wrap: wrap !important;
justify-content: space-between !important;
align-items: center !important;
gap: 4px !important;
width: 100% !important;
font-size: 11px !important;
}
/* Таблицы (Дети, Сертификаты, Заявки) */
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
/* Круглая кнопка "Наверх" справа снизу с тенью */
.nd-scroll-top-btn,
.nd-scroll-top-btn button,
.nd-scroll-top-btn a {
width: 36px !important;
height: 36px !important;
min-width: 36px !important;
min-height: 36px !important;
max-width: 36px !important;
max-height: 36px !important;
border-radius: 50% !important;
padding: 0 !important;
margin: 0 !important;
display: flex !important;
align-items: center !important;
justify-content: center !important;
box-shadow: 0 3px 10px rgba(0, 0, 0, 0.28) !important;
overflow: hidden !important;
}
.nd-scroll-top-btn svg,
.nd-scroll-top-btn img {
width: 16px !important;
height: 16px !important;
max-width: 16px !important;
max-height: 16px !important;
}
input:not([type="checkbox"]):not([type="radio"]),
select,
textarea {
max-width: 100% !important;
font-size: 16px !important;
}
/* Подвал: прижат к самому низу экрана */
footer, .footer, .nd-footer-root {
padding-top: 6px !important;
padding-bottom: 8px !important;
margin-top: auto !important;
margin-bottom: 0 !important;
min-height: 0 !important;
height: auto !important;
}
.nd-footer-title-box {
padding: 4px 8px !important;
margin: 0 0 2px 0 !important;
min-height: 0 !important;
height: auto !important;
}
.nd-footer-title-box * {
line-height: 1.05 !important;
margin-top: 0 !important;
margin-bottom: 1px !important;
padding-top: 0 !important;
padding-bottom: 0 !important;
font-size: 9.5px !important;
}
.nd-footer-title-box img {
max-height: 22px !important;
width: auto !important;
}
.nd-footer-bottom-row {
display: flex !important;
flex-direction: row !important;
flex-wrap: nowrap !important;
align-items: center !important;
justify-content: space-between !important;
gap: 4px !important;
width: 100% !important;
padding: 4px 6px !important;
margin: 0 !important;
min-height: 0 !important;
height: auto !important;
}
.nd-footer-bottom-row > * {
flex: 1 1 0 !important;
min-width: 0 !important;
margin: 0 !important;
padding: 0 !important;
min-height: 0 !important;
height: auto !important;
text-align: center !important;
}
.nd-footer-bottom-row * {
font-size: 7.5px !important;
line-height: 1.1 !important;
margin: 0 !important;
padding: 0 !important;
white-space: normal !important;
word-break: break-word !important;
}
.nd-footer-bottom-row svg,
.nd-footer-bottom-row img {
max-width: 10px !important;
max-height: 10px !important;
display: inline-block !important;
vertical-align: middle !important;
}
`;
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
// 1. Шапка ("ОРЕНБУРГСКАЯ ОБЛАСТЬ...")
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
// 2. Блок поиска ("Начните вводить..." сверху на всю ширину + кнопки "в картотеке" / "на карте" снизу в 1 строку)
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
var topSection = searchBox;
var sectionsHost = topSection.parentElement;
while (sectionsHost && !isRootOrUnsafe(sectionsHost) && sectionsHost.children.length < 3) {
topSection = sectionsHost;
sectionsHost = topSection.parentElement;
}
if (sectionsHost && !isRootOrUnsafe(sectionsHost)) {
sectionsHost.classList.add('nd-home-sections-host');
topSection.classList.add('nd-search-hero-box');
if (sectionsHost.firstElementChild !== topSection) {
sectionsHost.insertBefore(topSection, sectionsHost.firstElementChild);
}
}
}
// 3. Скрываем блоки направлений деятельности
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
// 4. Скрываем синий баннер "Записаться на программу дополнительного образования"
document.querySelectorAll('div, section, a').forEach(function(el) {
var txt = (el.textContent || '').trim();
if (txt.indexOf('Записаться на программу дополнительного образования') !== -1 && txt.length < 120) {
var box = el;
for (var i = 0; i < 4 && box; i++) {
if (!isRootOrUnsafe(box) && box.offsetHeight >= 60 && box.offsetHeight <= 480 && box.querySelector('a, button')) {
while (box.parentElement && !isRootOrUnsafe(box.parentElement) && box.parentElement.children.length === 1) {
box = box.parentElement;
}
box.classList.add('nd-hidden-block');
compactAncestors(box, 6);
break;
}
box = box.parentElement;
}
}
});
// 5. Объединяем два ряда карточек (Контакты/Вопросы/Информация + 3 карточки сертификатов) в единый блок 3x2
var infoGrid = null;
var infoTitles = ['Наши контакты', 'Часто задаваемые вопросы', 'Информация о работе навигатора'];
infoTitles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (!infoGrid && el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 100) {
var grid = findGridContainer(el, 3, 3);
if (grid) infoGrid = grid;
}
});
});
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
}
if (infoGrid && certsGrid && infoGrid !== certsGrid) {
infoGrid.classList.add('nd-unified-cards-grid');
compactAncestors(infoGrid, 6);
Array.prototype.forEach.call(infoGrid.children, function(card) {
card.classList.add('nd-info-card-item');
});
var certCards = Array.prototype.slice.call(certsGrid.children);
certCards.forEach(function(card) {
fixCertCardInternalLayout(card);
infoGrid.appendChild(card);
});
var oldCertsOuter = certsGrid;
while (oldCertsOuter.parentElement && !isRootOrUnsafe(oldCertsOuter.parentElement) && oldCertsOuter.parentElement.children.length === 1) {
oldCertsOuter = oldCertsOuter.parentElement;
}
oldCertsOuter.classList.add('nd-hidden-block');
} else if (infoGrid) {
infoGrid.classList.add('nd-unified-cards-grid');
Array.prototype.forEach.call(infoGrid.children, function(card) {
card.classList.add('nd-info-card-item');
});
}
document.querySelectorAll('.nd-unified-cards-grid *').forEach(function(el) {
var norm = (el.textContent || '').replace(/\s+/g, ' ').trim();
if (el.children.length === 0 && norm.indexOf('Информация о работе навигатора') !== -1 && norm.indexOf('дополнительного') !== -1) {
el.textContent = 'Информация о работе навигатора';
}
});
// 6. Страница статьи / новости (/blog/item/...)
var elNews1 = null;
var elNews2 = null;
document.querySelectorAll('a, div, span, li').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t === 'Актуальные новости' && el.children.length === 0) elNews1 = el;
if (t === 'Архив новостей' && el.children.length === 0) elNews2 = el;
});
if (elNews1 && elNews2) {
var newsSidebar = findCommonAncestor(elNews1, elNews2);
if (newsSidebar && !isRootOrUnsafe(newsSidebar)) {
while (newsSidebar.parentElement && !isRootOrUnsafe(newsSidebar.parentElement) && newsSidebar.parentElement.children.length === 1) {
newsSidebar = newsSidebar.parentElement;
}
newsSidebar.classList.add('nd-hidden-block');
compactAncestors(newsSidebar, 4);
}
}
var elHome = null;
var elParents = null;
document.querySelectorAll('a, span, li, div').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t === 'Главная' && el.children.length === 0 && !el.closest('header') && !el.closest('nav')) elHome = el;
if (t === 'Родителям' && el.children.length === 0 && !el.closest('header') && !el.closest('nav')) elParents = el;
});
if (elHome && elParents) {
var crumbs = findCommonAncestor(elHome, elParents);
if (crumbs && !isRootOrUnsafe(crumbs)) {
crumbs.classList.add('nd-breadcrumb-row');
compactAncestors(crumbs, 4);
}
}
document.querySelectorAll('div, span, p').forEach(function(el) {
var t = (el.textContent || '').trim();
if (t.indexOf('Дата создания:') !== -1 && t.length < 60) {
if (el.parentElement) {
el.parentElement.classList.add('nd-article-meta-row');
}
var card = el.parentElement;
while (card && !isRootOrUnsafe(card) && card.offsetHeight < 220) {
card = card.parentElement;
}
if (card && !isRootOrUnsafe(card)) {
card.classList.add('nd-article-card');
compactAncestors(card, 4);
}
}
});
// 7. Подвал + растягивание обёртки страницы на весь экран без пустоты снизу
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
var footerRoot = titleBox.parentElement;
if (footerRoot && !isRootOrUnsafe(footerRoot)) {
footerRoot.classList.add('nd-footer-root');
if (footerRoot.parentElement && !isRootOrUnsafe(footerRoot.parentElement)) {
footerRoot.parentElement.classList.add('nd-full-page-shell');
}
}
compactAncestors(titleBox, 4);
}
});
// 8. Фиксированная кнопка "Наверх"
document.querySelectorAll('button, a, div').forEach(function(el) {
var st = window.getComputedStyle(el);
if (st.position === 'fixed') {
var rect = el.getBoundingClientRect();
if (rect.width > 0 && rect.width <= 70 && rect.right > window.innerWidth - 70 && rect.bottom > window.innerHeight - 120 && (el.textContent || '').trim() === '') {
el.classList.add('nd-scroll-top-btn');
}
}
});
// 9. Пустые блоки-распорки
document.querySelectorAll('div, section').forEach(function(d) {
if (isRootOrUnsafe(d)) return;
if (d.classList.contains('nd-scroll-top-btn') || d.closest('.nd-scroll-top-btn')) return;
if ((d.innerText || '').trim() === '' && !d.querySelector('img, svg, input, iframe, canvas, video') && d.offsetHeight > 14) {
var bg = window.getComputedStyle(d).backgroundImage;
if (!bg || bg === 'none') {
d.classList.add('nd-empty-spacer');
}
}
});
// 10. Плитки в Личном кабинете -> 3 в ряд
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
// 11. Кнопки над таблицами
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