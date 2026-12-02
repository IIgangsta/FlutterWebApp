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

  var styleId = 'navigator-do-mobile-fix-v11';
  [
    'navigator-do-mobile-fix-v4',
    'navigator-do-mobile-fix-v5',
    'navigator-do-mobile-fix-v6',
    'navigator-do-mobile-fix-v7',
    'navigator-do-mobile-fix-v8',
    'navigator-do-mobile-fix-v9',
    'navigator-do-mobile-fix-v10'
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
      }

      *, *::before, *::after {
        box-sizing: border-box !important;
      }

      /* 1. Шапка: не обрезается сверху и не оставляет белую полосу снизу */
      header, nav, .header, .navbar, .nd-header-root {
        width: 100% !important;
        max-width: 100vw !important;
        padding: 6px 10px !important;
        min-height: 44px !important;
        height: auto !important;
        max-height: none !important;
        margin: 0 !important;
        left: 0 !important;
        right: 0 !important;
        top: 0 !important;
        transform: none !important;
        overflow: visible !important;
        display: flex !important;
        align-items: center !important;
      }
      header > *, nav > *, .nd-header-root > * {
        max-width: 100% !important;
        min-height: 0 !important;
        height: auto !important;
        margin-top: 0 !important;
        margin-bottom: 0 !important;
        padding-top: 0 !important;
        padding-bottom: 0 !important;
        top: 0 !important;
        left: 0 !important;
        transform: none !important;
      }
      header img, nav img, .nd-header-root img {
        max-height: 26px !important;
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
        max-width: calc(100vw - 68px) !important;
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
        font-size: 9.5px !important;
        line-height: 1.18 !important;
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
        min-width: 40px !important;
        min-height: 40px !important;
        width: 40px !important;
        height: 40px !important;
        padding: 6px !important;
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
width: 24px !important;
height: 24px !important;
max-width: 24px !important;
max-height: 24px !important;
}
header button span,
nav button span,
.nd-header-root button span,
.nd-header-fixed button span,
header button i,
nav button i,
.nd-header-root button i,
.nd-header-fixed button i {
transform: scale(1.4) !important;
font-size: 22px !important;
}
/* 2. Временно скрываем блоки с направлениями деятельности */
.nd-hidden-dirs {
display: none !important;
}
/* 3. Жёсткое сокращение пробелов между шапкой и всеми блоками */
main, .v-main, .v-main__wrap, section, .section, .container, .container-fluid, .wrapper, .nd-compact-section {
min-height: 0 !important;
height: auto !important;
}
main, .v-main, .v-main__wrap {
padding-top: 4px !important;
margin-top: 0 !important;
}
main > div, .v-main__wrap > div, section, .section, .nd-compact-section {
padding-top: 4px !important;
padding-bottom: 4px !important;
margin-top: 0 !important;
margin-bottom: 6px !important;
}
header + *, nav + *, .nd-header-root + * {
margin-top: 0 !important;
padding-top: 4px !important;
}
.nd-empty-spacer {
display: none !important;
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
input:not([type="checkbox"]):not([type="radio"]),
select,
textarea {
max-width: 100% !important;
font-size: 16px !important;
}
/* Сетка 3 в ряд (контакты, плитки кабинета) */
.nd-grid-3 {
display: grid !important;
grid-template-columns: repeat(3, minmax(0, 1fr)) !important;
gap: 6px !important;
width: 100% !important;
margin-top: 0 !important;
margin-bottom: 6px !important;
}
.nd-grid-3 > * {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
margin: 0 !important;
padding: 6px 4px !important;
min-height: 54px !important;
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
max-width: 20px !important;
max-height: 20px !important;
margin-bottom: 3px !important;
}
/* 4. Карточки сертификатов: 3 в ряд, маленькие картинки снизу, текст сверху */
.nd-grid-3-certs {
display: grid !important;
grid-template-columns: repeat(3, minmax(0, 1fr)) !important;
gap: 6px !important;
width: 100% !important;
margin-top: 0 !important;
margin-bottom: 6px !important;
}
.nd-grid-3-certs > * {
width: 100% !important;
max-width: 100% !important;
min-width: 0 !important;
flex: none !important;
margin: 0 !important;
padding: 7px 5px 5px 5px !important;
min-height: 88px !important;
height: auto !important;
border-radius: 12px !important;
display: flex !important;
flex-direction: column !important;
justify-content: space-between !important;
align-items: stretch !important;
overflow: hidden !important;
position: relative !important;
background-position: right 4px bottom 4px !important;
background-size: 30px auto !important;
background-repeat: no-repeat !important;
}
.nd-grid-3-certs > * > a,
.nd-grid-3-certs > * > div {
width: 100% !important;
height: 100% !important;
min-height: 76px !important;
margin: 0 !important;
padding: 0 !important;
display: flex !important;
flex-direction: column !important;
justify-content: space-between !important;
align-items: stretch !important;
position: static !important;
background-position: right bottom !important;
background-size: 30px auto !important;
background-repeat: no-repeat !important;
}
.nd-grid-3-certs .nd-cert-text {
position: relative !important;
z-index: 3 !important;
font-size: 9.5px !important;
line-height: 1.15 !important;
font-weight: 600 !important;
text-align: left !important;
margin: 0 0 4px 0 !important;
padding: 0 !important;
width: 100% !important;
max-width: 100% !important;
word-break: normal !important;
overflow-wrap: break-word !important;
order: -1 !important;
}
.nd-grid-3-certs .nd-cert-icons-row {
display: flex !important;
flex-direction: row !important;
align-items: flex-end !important;
justify-content: flex-end !important;
gap: 3px !important;
width: 100% !important;
min-height: 20px !important;
margin-top: auto !important;
position: static !important;
z-index: 1 !important;
}
.nd-grid-3-certs img,
.nd-grid-3-certs svg {
position: static !important;
inset: auto !important;
top: auto !important;
left: auto !important;
right: auto !important;
bottom: auto !important;
transform: none !important;
max-width: 18px !important;
max-height: 18px !important;
width: auto !important;
height: auto !important;
object-fit: contain !important;
margin: 0 !important;
flex-shrink: 1 !important;
}
/* 5. Компактный синий баннер "Записаться на программу" */
.nd-banner-compact {
padding: 12px 14px !important;
min-height: auto !important;
height: auto !important;
border-radius: 14px !important;
margin-top: 0 !important;
margin-bottom: 6px !important;
display: flex !important;
flex-direction: column !important;
align-items: flex-start !important;
justify-content: center !important;
gap: 8px !important;
}
.nd-banner-compact h1,
.nd-banner-compact h2,
.nd-banner-compact h3,
.nd-banner-compact p,
.nd-banner-compact div,
.nd-banner-compact span {
font-size: 14px !important;
line-height: 1.25 !important;
margin: 0 !important;
padding: 0 !important;
max-width: 100% !important;
}
.nd-banner-compact a,
.nd-banner-compact button {
padding: 6px 14px !important;
font-size: 12px !important;
border-radius: 8px !important;
margin: 0 !important;
min-height: 0 !important;
}
/* 6. Компактный и лаконичный подвал сайта */
footer, .footer, .nd-footer-compact {
padding: 10px 12px !important;
margin-top: 8px !important;
margin-bottom: 0 !important;
min-height: 0 !important;
height: auto !important;
}
footer *, .footer *, .nd-footer-compact * {
min-height: 0 !important;
margin-top: 2px !important;
margin-bottom: 2px !important;
padding-top: 0 !important;
padding-bottom: 0 !important;
font-size: 10.5px !important;
line-height: 1.25 !important;
}
footer img, .footer img, .nd-footer-compact img {
max-height: 28px !important;
width: auto !important;
margin-bottom: 4px !important;
}
.nd-footer-compact .nd-footer-inner {
display: flex !important;
flex-direction: column !important;
align-items: center !important;
text-align: center !important;
gap: 4px !important;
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
// 2. Временно скрываем блоки направлений деятельности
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
dirsGrid.classList.add('nd-hidden-dirs');
compactAncestors(dirsGrid, 4);
}
}
// 3. Синий баннер "Записаться на программу дополнительного образования"
document.querySelectorAll('div, section, a').forEach(function(el) {
var txt = (el.textContent || '').trim();
if (txt.indexOf('Записаться на программу дополнительного образования') !== -1 && txt.length < 120) {
var box = el;
for (var i = 0; i < 4 && box; i++) {
if (!isRootOrUnsafe(box) && box.offsetHeight >= 110 && box.offsetHeight <= 480 && box.querySelector('a, button')) {
box.classList.add('nd-banner-compact');
compactAncestors(box, 5);
break;
}
box = box.parentElement;
}
}
});
// 4. Карточки сертификатов -> 3 в ряд + разнесение текста и уменьшенных картинок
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
var certsGrid = findCommonAncestor(elCert1, elCert2);
if (certsGrid && certsGrid.children.length >= 3) {
certsGrid.classList.add('nd-grid-3-certs');
compactAncestors(certsGrid, 5);
Array.prototype.forEach.call(certsGrid.children, function(card) {
fixCertCardInternalLayout(card);
});
}
}
// 5. Блоки "Наши контакты", "Часто задаваемые вопросы", "Информация..." -> 3 в ряд + сжатие отступов
var infoTitles = ['Наши контакты', 'Часто задаваемые вопросы', 'Информация о работе навигатора'];
infoTitles.forEach(function(title) {
document.querySelectorAll('a, div, span').forEach(function(el) {
if (el.textContent && el.textContent.indexOf(title) !== -1 && el.textContent.length < 100) {
var grid = findGridContainer(el, 3, 3);
if (grid) {
grid.classList.add('nd-grid-3');
compactAncestors(grid, 5);
}
}
});
});
// 6. Компактный подвал сайта
document.querySelectorAll('footer, div').forEach(function(el) {
var txt = (el.textContent || '').trim();
if (txt.indexOf('Министерство образования Оренбургской области') !== -1 && txt.length < 300) {
var footerBox = el;
while (footerBox.parentElement && !isRootOrUnsafe(footerBox.parentElement) && footerBox.parentElement.textContent.length < 350) {
footerBox = footerBox.parentElement;
}
footerBox.classList.add('nd-footer-compact');
if (footerBox.firstElementChild) {
footerBox.firstElementChild.classList.add('nd-footer-inner');
}
}
});
// 7. Скрываем пустые div-распорки без текста, картинок и инпутов
document.querySelectorAll('main div, section div').forEach(function(d) {
if (d.children.length === 0 && (d.textContent || '').trim() === '' && !d.querySelector('img, svg, input') && d.offsetHeight > 24) {
var bg = window.getComputedStyle(d).backgroundImage;
if (!bg || bg === 'none') {
d.classList.add('nd-empty-spacer');
}
}
});
// 8. Плитки в Личном кабинете -> 3 в ряд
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
// 9. Кнопки над таблицами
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