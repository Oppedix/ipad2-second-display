// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 Oppedix
//
// iPad 2 come secondo monitor via cavo USB o Wi-Fi, senza app né jailbreak sull'iPad e senza catturare lo schermo.
// macOS lo tratta come schermo esteso AirPlay: un ricevitore locale (uxplay/) riceve il video, qui si decodifica, si
// cerca cosa è cambiato e si manda all'iPad come JPEG -> Web Inspector di Safari (servizio USB di iOS) -> pagina
// Via Wi-Fi la strada è un'altra (vedi Wireless): la pagina si collega al Mac con le chiavi ricevute dal cavo.
//
// Uso:   apri «iPad 2» sul Mac e tocca «Mac» sulla Home dell'iPad. Chiudi la finestra sul Mac: tutto si spegne.
// Una volta sola, sull'iPad: Impostazioni > Safari > Avanzate > Ispettore web; Generali > Blocco automatico > Mai;
//        icona «Mac» dal profilo Mac.mobileconfig (solo un collegamento, nessun permesso).
// Una volta sola, sul Mac: Accessibilità, per il tocco e per collegare lo schermo da soli.
// Build: make install     Prova: make check
#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CommonCrypto/CommonCrypto.h>
#import <CoreAudio/CoreAudio.h>
#import <ImageIO/ImageIO.h>
#import <Network/Network.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <VideoToolbox/VideoToolbox.h>
#import <arpa/inet.h>
#import <dlfcn.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <pthread/qos.h>
#import <Carbon/Carbon.h>
#import <sys/socket.h>
#import "raop.h"
#import "dnssd.h"

#define NAME "iPad 2"
#define MAC "02:69:50:61:64:32" // identità del ricevitore, inventata ma fissa: macOS ricorda la disposizione
#define ROUGH 0.35  // qualità JPEG mentre quasi tutto lo schermo si muove
#define QUICK 0.2   // prima immagine di una pagina nuova: resta un attimo, e via Wi-Fi conta quanto pesa
#define FINE 0.8    // qualità normale, e del ritocco appena il movimento si ferma
// differenza per canale (su 255) da ignorare, dovuta alla compressione video di AirPlay
#define MOVING 10 // in movimento: inseguire il rumore costerebbe il triplo dei dati
#define STILL 0   // ritocco quando tutto si ferma: esatto, così a riposo il confronto salta righe intere
#define SOFT 40   // nel secondo dopo un cambio di pagina: il video si ripulisce a più riprese, e ogni volta sembrerebbe tutto nuovo

// --- API private di macOS: dispositivi iOS via USB ------------------------------------------
typedef const void *AMDevice;
struct AMNote { AMDevice device; unsigned msg; };
static int (*AMDeviceConnect)(AMDevice), (*AMDeviceDisconnect)(AMDevice), (*AMDeviceIsPaired)(AMDevice),
    (*AMDevicePair)(AMDevice), (*AMDeviceValidatePairing)(AMDevice), (*AMDeviceStartSession)(AMDevice),
    (*AMDeviceStopSession)(AMDevice),
    (*AMDeviceSecureStartService)(AMDevice, CFStringRef, CFDictionaryRef, void **),
    (*AMDServiceConnectionSend)(void *, const void *, size_t),
    (*AMDServiceConnectionReceive)(void *, void *, size_t),
    (*AMDServiceConnectionGetSocket)(void *),
    (*AMDeviceNotificationSubscribe)(void (*)(struct AMNote *, void *), unsigned, unsigned, void *, void **);
static CFTypeRef (*AMDeviceCopyValue)(AMDevice, CFStringRef, CFStringRef);
static void (*AMDServiceConnectionInvalidate)(void *);

static BOOL LoadMobileDevice(void) {
    void *h = dlopen("/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice", RTLD_NOW);
#define LOAD(f) if (!h || !(f = dlsym(h, #f))) return NO
    LOAD(AMDeviceConnect); LOAD(AMDeviceDisconnect); LOAD(AMDeviceIsPaired); LOAD(AMDevicePair);
    LOAD(AMDeviceValidatePairing); LOAD(AMDeviceStartSession); LOAD(AMDeviceStopSession);
    LOAD(AMDeviceSecureStartService); LOAD(AMDServiceConnectionSend); LOAD(AMDServiceConnectionReceive);
    LOAD(AMDeviceNotificationSubscribe); LOAD(AMDeviceCopyValue); LOAD(AMDServiceConnectionInvalidate); LOAD(AMDServiceConnectionGetSocket);
    return YES;
}

// --- Finestra: Mac e iPad con in mezzo lo stato, cosa fare, e un pulsante solo quando serve ----
static BOOL gItalian;
#define L(it, en) (gItalian ? it : en)
static NSImageView *gState, *gCable[2];
static NSTextField *gTitle, *gHint;
static NSButton *gButton;
static NSSegmentedControl *gChoice;
static volatile BOOL gQuit;
static volatile BOOL gWifi, gAuto; // si disegna via Wi-Fi; si passa da soli al Wi-Fi quando il cavo si stacca
static volatile double gLater = 0.4; // attesa che copre le pause del Wi-Fi: cresce fino a 0,8 s se il suono arriva tardi
static volatile BOOL gSound, gSpeaker; // via Wi-Fi il suono è scelto sull'iPad; in questo momento esce da lì

static void UseWifi(BOOL yes) {
    gWifi = yes;
    dispatch_async(dispatch_get_main_queue(), ^{ gChoice.selectedSegment = gWifi; });
}

static CGPoint Pointer(void) {
    CGEventRef now = CGEventCreate(NULL);
    CGPoint p = CGEventGetLocation(now);
    CFRelease(now);
    return p;
}
static double Now(void) {
    struct timespec t;
    clock_gettime(CLOCK_REALTIME, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}
static NSImage *Symbol(NSString *name, double size, NSFontWeight weight) {
    return [[NSImage imageWithSystemSymbolName:name accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:size weight:weight]];
}
static void Status(NSString *symbol, NSColor *color, NSString *title, NSString *hint, NSString *button, SEL action) {
    static NSString *last;
    NSString *now = [title stringByAppendingString:hint];
    if ([now isEqual:last]) return;
    last = now;
    fprintf(stderr, "%s\n", title.UTF8String);
    dispatch_async(dispatch_get_main_queue(), ^{
        [gState setSymbolImage:Symbol(symbol, 24, NSFontWeightSemibold) withContentTransition:[NSSymbolReplaceContentTransition transition]];
        gState.contentTintColor = gCable[0].contentTintColor = gCable[1].contentTintColor = color;
        for (int i = 0; i < 2; i++) gCable[i].image = Symbol(gWifi ? @"wave.3.right" : @"ellipsis", 17, NSFontWeightBold);
        gTitle.stringValue = title;
        gHint.stringValue = hint;
        gButton.hidden = !button;
        gButton.title = button ?: @"";
        gButton.action = action;
        [gState.window setContentSize:gState.window.contentView.fittingSize]; // alta quanto serve
    });
}
static NSTextField *Label(NSFont *font, NSColor *color) {
    NSTextField *l = [NSTextField wrappingLabelWithString:@""];
    l.font = font;
    l.textColor = color;
    l.alignment = NSTextAlignmentCenter;
    l.selectable = NO;
    l.preferredMaxLayoutWidth = 280;
    return l;
}
static NSWindow *StatusWindow(void) {
    NSImageView *mac = [NSImageView imageViewWithImage:Symbol(@"laptopcomputer", 44, NSFontWeightLight)];
    NSImageView *ipad = [NSImageView imageViewWithImage:Symbol(@"ipad.gen1.landscape", 42, NSFontWeightLight)];
    for (int i = 0; i < 2; i++) gCable[i] = [NSImageView imageViewWithImage:Symbol(@"ellipsis", 17, NSFontWeightBold)];
    gState = [NSImageView new];
    [gState.widthAnchor constraintEqualToConstant:34].active = YES; // simboli diversi, stesso posto
    [gState.heightAnchor constraintEqualToConstant:34].active = YES;
    NSStackView *link = [NSStackView stackViewWithViews:@[mac, gCable[0], gState, gCable[1], ipad]];
    link.spacing = 9;
    [mac.widthAnchor constraintEqualToAnchor:ipad.widthAnchor].active = YES; // lo stato resta in centro
    gTitle = Label([NSFont systemFontOfSize:17 weight:NSFontWeightSemibold], NSColor.labelColor);
    gHint = Label([NSFont systemFontOfSize:13], NSColor.secondaryLabelColor);
    gButton = [NSButton buttonWithTitle:@"" target:NSApp.delegate action:NULL];
    gButton.controlSize = NSControlSizeLarge;
    gButton.hidden = YES;
    gChoice = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Cavo", @"Cable"), @"Wi-Fi"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:NSApp.delegate action:@selector(chooseLink:)];
    gChoice.selectedSegment = 0;
    gChoice.accessibilityLabel = L(@"Collegamento", @"Connection");
    NSButton *automatic = [NSButton checkboxWithTitle:L(@"Passa al Wi-Fi quando stacco il cavo", @"Switch to Wi-Fi when unplugged") target:NSApp.delegate action:@selector(chooseAuto:)];
    automatic.state = gAuto;

    NSTextField *where = [NSTextField labelWithString:L(@"Suono via Wi-Fi:", @"Sound on Wi-Fi:")];
    NSSegmentedControl *speaker = [NSSegmentedControl segmentedControlWithLabels:@[@"Mac", @"iPad"]
        trackingMode:NSSegmentSwitchTrackingSelectOne target:NSApp.delegate action:@selector(chooseSound:)];
    speaker.selectedSegment = gSound;
    speaker.accessibilityLabel = where.stringValue;

    NSStackView *all = [NSStackView stackViewWithViews:@[link, gTitle, gHint, gButton, gChoice, automatic, [NSStackView stackViewWithViews:@[where, speaker]]]];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.spacing = 5;
    [all setCustomSpacing:18 afterView:link];
    [all setCustomSpacing:16 afterView:gHint];
    [all setCustomSpacing:20 afterView:gButton];
    [all setCustomSpacing:12 afterView:gChoice];
    [all setCustomSpacing:8 afterView:automatic];
    all.edgeInsets = NSEdgeInsetsMake(44, 24, 28, 24);
    [all.widthAnchor constraintEqualToConstant:340].active = YES;

    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 340, 200)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:NO];
    w.title = @NAME;
    w.titleVisibility = NSWindowTitleHidden;
    w.titlebarAppearsTransparent = YES;
    w.movableByWindowBackground = YES;
    w.contentView = all;
    return w;
}

// --- Confronto tra fotogrammi: cosa è cambiato davvero e cosa si è solo spostato -------------
#undef B
#define B 16      // lato del blocco in pixel, lo stesso dei blocchi JPEG
#define ZONES 4   // zone al massimo per aggiornamento
typedef struct { int x0, y0, x1, y1, used; } Box; // used: pixel davvero cambiati al suo interno
typedef struct { Box zones[ZONES]; int count; Box moved; int dy; } Delta; // dy != 0: moved va riempita con le righe che stavano dy più in basso
typedef struct { const uint8_t *px; size_t stride; } Pixels;

static int Area(Box b) { return (b.x1 - b.x0) * (b.y1 - b.y0); }
static int Covered(Delta d) { int sum = 0; for (int i = 0; i < d.count; i++) sum += Area(d.zones[i]); return sum; }
static int Used(Delta d) { int sum = 0; for (int i = 0; i < d.count; i++) sum += d.zones[i].used; return sum; }
static Box Join(Box a, Box b) { return (Box){MIN(a.x0, b.x0), MIN(a.y0, b.y0), MAX(a.x1, b.x1), MAX(a.y1, b.y1), a.used + b.used}; }

static inline BOOL Same(const uint8_t *a, const uint8_t *b, int n, uint8_t tolerance) {
    uint8_t bad = 0;
    for (int i = 0; i < n; i++) bad |= (uint8_t)(a[i] > b[i] ? a[i] - b[i] : b[i] - a[i]) > tolerance; // il compilatore la fa a 16 byte per volta
    return !bad;
}
// Segna i blocchi di r in cui cur differisce da prev spostato di dy righe; restituisce quanti sono.
static int Changed(Pixels prev, Pixels cur, Box r, int dy, int tolerance, uint8_t *map, int cols) {
    int total = 0;
    for (int by = r.y0 / B; by * B < r.y1; by++) {
        BOOL equal = YES; // di solito quasi tutto lo schermo è fermo: prima un confronto veloce di righe intere
        for (int y = MAX(by * B, r.y0); equal && y < MIN(by * B + B, r.y1); y++)
            equal = y + dy >= r.y0 && y + dy < r.y1 && !memcmp(cur.px + y * cur.stride + r.x0 * 4, prev.px + (y + dy) * prev.stride + r.x0 * 4, (r.x1 - r.x0) * 4);
        if (equal) { memset(map + by * cols + r.x0 / B, 0, (r.x1 - 1) / B - r.x0 / B + 1); continue; }
        for (int bx = r.x0 / B; bx * B < r.x1; bx++) {
            int x = MAX(bx * B, r.x0), n = (MIN(bx * B + B, r.x1) - x) * 4;
            BOOL same = YES;
            for (int y = MAX(by * B, r.y0); same && y < MIN(by * B + B, r.y1); y++)
                same = y + dy >= r.y0 && y + dy < r.y1 && Same(cur.px + y * cur.stride + x * 4, prev.px + (y + dy) * prev.stride + x * 4, n, tolerance);
            total += map[by * cols + bx] = !same;
        }
    }
    return total;
}
// Spostamento verticale di r, votato dai tratti di riga riconoscibili (unici); 0 se non è uno scorrimento.
// A tratti e non a righe intere: basta un pixel ritoccato dalla compressione, o il cursore, per rovinare una riga.
static int FindScroll(Pixels prev, Pixels cur, Box r) {
    enum { SLOTS = 1 << 15, PIECE = 64, MAXH = 4096 };
    static struct { uint64_t h; int row, seen; } table[SLOTS]; // usata solo dal thread di invio
    static int votes[2 * MAXH];
    int h = r.y1 - r.y0, pieces = (r.x1 - r.x0) / PIECE;
    if (h < 96 || h >= MAXH || pieces < 2 || h * pieces > SLOTS / 2) return 0;
    memset(table, 0, sizeof table); memset(votes, 0, sizeof votes);
    int best = 0, matched = 0;
    for (int pass = 0; pass < 2; pass++) for (int y = r.y0; y < r.y1; y++) for (int k = 0; k < pieces; k++) {
        const uint32_t *w = (const uint32_t *)((pass ? cur.px + y * cur.stride : prev.px + y * prev.stride)) + r.x0 + k * PIECE;
        uint64_t id = 1469598103934665603ULL + k; // k: un tratto si confronta solo con quelli della sua colonna
        for (int x = 0; x < PIECE; x += 2) id = (id ^ (w[x] & 0xf0f0f0)) * 1099511628211ULL; // il rumore sta nei bit bassi
        int i = (id ^ id >> 32) % SLOTS;
        while (table[i].seen && table[i].h != id) i = (i + 1) % SLOTS;
        if (!pass) { table[i].h = id; table[i].row = y; table[i].seen++; continue; }
        if (table[i].seen != 1) continue;
        matched++;
        int v = table[i].row - y + MAXH;
        if (++votes[v] > votes[best]) best = v;
    }
    return votes[best] >= 8 && votes[best] * 3 > matched ? best - MAXH : 0; // se conviene davvero lo verifica Compare
}
// w, h: schermo. r: zona da controllare. count == 0 e dy == 0: identici.
static Delta Compare(Pixels prev, Pixels cur, int w, int h, Box r, int tolerance) {
    Delta d = {.count = 0};
    int cols = (w + B - 1) / B, rows = (h + B - 1) / B;
    uint8_t map[rows * cols], moved[rows * cols];
    memset(map, 0, sizeof map);
    int changed = Changed(prev, cur, r, 0, tolerance, map, cols);
    if (!changed) return d;
    Box all = {w, h, 0, 0};
    for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++)
        if (map[y * cols + x]) all = Join(all, (Box){x * B, y * B, MIN(w, x * B + B), MIN(h, y * B + B)});
    int dy = FindScroll(prev, cur, all);
    if (dy) {
        memset(moved, 0, sizeof moved);
        if (Changed(prev, cur, all, dy, tolerance, moved, cols) * 3 < changed * 2) { d.dy = dy; d.moved = all; memcpy(map, moved, sizeof map); }
    }
    // righe di blocchi contigui, poi unite finché conviene: per l'iPad una zona in più costa come 1/12 di schermo
    Box list[rows * cols]; int n = 0;
    for (int y = 0; y < rows; y++) for (int x = 0; x < cols; x++) {
        if (!map[y * cols + x]) continue;
        int e = x;
        while (e + 1 < cols && map[y * cols + e + 1]) e++;
        Box run = {x * B, y * B, MIN(w, (e + 1) * B), MIN(h, y * B + B)};
        run.used = Area(run);
        int k = 0;
        while (k < n && !(list[k].x0 == run.x0 && list[k].x1 == run.x1 && list[k].y1 == run.y0)) k++;
        if (k < n) list[k] = Join(list[k], run); else list[n++] = run;
        x = e;
    }
    while (n > 1) {
        int bi = 0, bj = 1, waste = INT_MAX;
        if (n > 64) waste = 0; // troppi frammenti: si uniscono i primi due senza cercare la coppia migliore
        else for (int i = 0; i < n; i++) for (int j = i + 1; j < n; j++) {
            Box u = Join(list[i], list[j]);
            int c = Area(u) - u.used;
            if (c < waste) { waste = c; bi = i; bj = j; }
        }
        if (n <= ZONES && waste > w * h / 12) break;
        list[bi] = Join(list[bi], list[bj]);
        list[bj] = list[--n];
    }
    int sum = 0;
    Box whole = {w, h, 0, 0};
    for (int i = 0; i < n; i++) { sum += Area(list[i]); whole = Join(whole, list[i]); }
    if (n > 1 && sum * 3 > Area(whole) * 2) { list[0] = whole; n = 1; } // si toccano o si sovrappongono: una sola costa meno
    memcpy(d.zones, list, n * sizeof(Box));
    d.count = n;
    return d;
}

// Porta model (ciò che mostra l'iPad) allo stato nuovo: le stesse mosse che farà la pagina.
static void Apply(uint8_t *model, size_t stride, Pixels cur, Delta d) {
    int n = (d.moved.x1 - d.moved.x0) * 4, h = d.moved.y1 - d.moved.y0 - abs(d.dy);
    if (d.dy) for (int i = 0; i < h; i++) {
        int y = d.dy > 0 ? d.moved.y0 + i : d.moved.y1 - 1 - i;
        memmove(model + y * stride + d.moved.x0 * 4, model + (y + d.dy) * stride + d.moved.x0 * 4, n);
    }
    for (int i = 0; i < d.count; i++) for (int y = d.zones[i].y0; y < d.zones[i].y1; y++)
        memcpy(model + y * stride + d.zones[i].x0 * 4, cur.px + y * cur.stride + d.zones[i].x0 * 4, (d.zones[i].x1 - d.zones[i].x0) * 4);
}

// --- Schermo AirPlay ------------------------------------------------------------------------
// --- Collegamento con la pagina dell'iPad: cavo (Inspector) o Wi-Fi (Wireless) ---------------
@interface Link : NSObject {
@protected
    unsigned _width, _height, _drawn;
    double _lead;
    NSMutableData *_blobs;
}
@property(readonly) unsigned width, height, drawn;
@property(readonly) double lead; // secondi perché un'immagine arrivi e sia disegnata, in media
@property(readonly) NSMutableData *blobs; // immagini da spedire accanto al JavaScript; nil se viaggia solo testo
@end
@interface Wireless : Link
@property(readonly) BOOL ready;    // l'iPad è collegato e ha dimostrato di avere le chiavi
@property(readonly) BOOL sounding; // l'iPad può suonare: iOS lo permette solo dopo un tocco
- (void)play:(const int16_t *)pcm frames:(unsigned)n at:(double)at;
@end
static Wireless *gNet; // c'è solo se il Wi-Fi è scelto o può servire

@interface Screen : NSObject
@property(readonly) BOOL running; // macOS sta usando questo schermo
- (void)touched;
- (NSScreen *)screen;
@end
@implementation Screen {
    raop_t *_raop;
    dnssd_t *_dns;
    CMVideoFormatDescriptionRef _format;
    VTDecompressionSessionRef _decoder;
    dispatch_semaphore_t _ready;
    CGColorSpaceRef _srgb;
    AudioConverterRef _audio;
    double _at; // istante del fotogramma in arrivo, sull'orologio di macOS che data anche il suono
    struct { CVPixelBufferRef image; double at; } _line[64]; // da consegnare, il più vecchio per primo. Di solito conta solo l'ultimo
    int _count;
    double _voice, _touch; // ultimo suono udibile, ultimo tocco
    CVPixelBufferRef _shown; // ultimo consegnato, tenuto per il ritocco
    uint8_t *_model; // ciò che mostra l'iPad. Si confronta con questo e non col fotogramma prima, o le tolleranze si sommerebbero
    int _w, _h;
    BOOL _whole;     // il prossimo invio è lo schermo intero
    CGRect _rough;   // zona consegnata in bassa qualità, da ritoccare
    BOOL _turn;      // tocca al ritocco: mai due strisce di fila se c'è un fotogramma da guardare
    CFAbsoluteTime _lastBig, _lastFrame, _net, _fresh; // _net: ultimo cambio netto di gran parte dello schermo; _fresh: idem, ma isolato, non un video
    BOOL _dirty;     // dopo l'ultimo cambio di pagina si è lasciato indietro qualche ritocco del video
}
static void Nothing(void *c) {}
static volatile float gGain = 1;
static double FirstVolume(void *c) { return -10; } // da -30 (minimo) a 0
static void Volume(void *c, float db) { gGain = db < -100 ? 0 : powf(10, db / 20); }
static void NoReset(void *c, int reason) {}
static void NoVideoReset(void *c, reset_type_t type) {}
static void NoLog(void *c, int level, const char *message) {}
static int OnlyH264(void *c, video_codec_t codec, unsigned short sw, unsigned short sh, unsigned short x, unsigned short y, unsigned short w, unsigned short h) {
    return codec == VIDEO_CODEC_H265 ? -1 : 0;
}
static void Running(void *c, bool on) {
    Screen *s = (__bridge Screen *)c;
    s->_running = on;
    s->_whole = YES;
}
static void Video(void *c, raop_ntp_t *n, video_decode_struct *v) {
    Screen *s = (__bridge Screen *)c;
    static __thread BOOL quick; // thread di UxPlay: di suo ha una priorità normale, e con il Mac occupato aspetterebbe
    if (!quick) quick = !pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    s->_at = v->ntp_time_local / 1e9;
    [s decode:v->data length:v->data_len];
}
#define SOUND 480 // campioni per pacchetto AAC-ELD, a 44100 Hz stereo
static OSStatus Packet(AudioConverterRef k, UInt32 *n, AudioBufferList *to, AudioStreamPacketDescription **about, void *from) {
    static AudioStreamPacketDescription d;
    audio_decode_struct *a = *(audio_decode_struct **)from;
    if (!a) { *n = 0; return 1; }
    *(audio_decode_struct **)from = NULL; // un pacchetto per chiamata
    d = (AudioStreamPacketDescription){0, 0, a->data_len};
    to->mBuffers[0].mData = a->data;
    to->mBuffers[0].mDataByteSize = a->data_len;
    if (about) *about = &d;
    *n = 1;
    return 0;
}
static void Audio(void *c, raop_ntp_t *n, audio_decode_struct *a) {
    Screen *s = (__bridge Screen *)c;
    if (a->ct != 8) return; // con lo schermo macOS manda sempre AAC-ELD
    if (!s->_audio) {
        AudioStreamBasicDescription from = {44100, kAudioFormatMPEG4AAC_ELD, 0, 0, SOUND, 0, 2, 0, 0},
            to = {44100, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 4, 1, 4, 2, 16, 0};
        if (AudioConverterNew(&from, &to, &s->_audio)) return;
    }
    int16_t pcm[SOUND * 2];
    AudioBufferList out = {1, {{2, sizeof pcm, pcm}}};
    UInt32 frames = SOUND;
    double at = a->ntp_time_local / 1e9;
    AudioConverterFillComplexBuffer(s->_audio, Packet, &a, &frames, &out, NULL);
    if (frames) [s heard:pcm frames:frames at:at];
}
static void Decoded(void *c, void *frame, OSStatus status, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duration) {
    Screen *s = (__bridge Screen *)c;
    if (status || !image) return;
    @synchronized(s) {
        // in attesa del suono la fila si allunga: 30 al secondo bastano, l'iPad non ne disegna di più
        if (s->_count > 1 && s->_at - s->_line[s->_count - 2].at < 0.03) CVPixelBufferRelease(s->_line[--s->_count].image);
        if (s->_count == 64) CVPixelBufferRelease([s take:INFINITY]);
        s->_line[s->_count].image = CVPixelBufferRetain(image);
        s->_line[s->_count++].at = s->_at;
    }
    dispatch_semaphore_signal(s->_ready);
}

- (instancetype)initWithWidth:(unsigned)w height:(unsigned)h {
    self = [super init];
    _w = w; _h = h; _whole = YES;
    _model = calloc(w * h, 4);
    _ready = dispatch_semaphore_create(0);
    _rough = CGRectNull;
    _srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ntp_global_init(); });

    int error = 0;
    const char mac[6] = {0x02, 0x69, 0x50, 0x61, 0x64, 0x32}; // MAC
    _dns = dnssd_init(NAME, strlen(NAME), mac, sizeof mac, 0, &error);
    if (!_dns || error) return nil;
    const int off[] = {0, 3, 4, 8, 23, 24, 26, 27, 29, 31, 42}; // solo schermo in H.264, niente video in streaming. Col 27 macOS cerca prima un Wi-Fi diretto, per 5 s
    for (int i = 0; i < sizeof off / sizeof *off; i++) dnssd_set_airplay_features(_dns, off[i], 0);
    raop_callbacks_t cb = {
        .cls = (__bridge void *)self, .video_process = Video, .mirror_video_running = Running, .video_set_codec_and_size = OnlyH264,
        .audio_process = Audio, .audio_set_client_volume = FirstVolume, .audio_set_volume = Volume, .audio_flush = Nothing, .audio_stop_coverart_rendering = Nothing,
        .conn_init = Nothing, .conn_destroy = Nothing, .conn_feedback = Nothing, .conn_reset = NoReset,
        .video_reset = NoVideoReset, .video_flush = Nothing, .video_pause = Nothing, .video_resume = Nothing,
    };
    if (!(_raop = raop_init(&cb))) return nil;
    raop_set_log_callback(_raop, NoLog, NULL);
    if (raop_init2(_raop, 0, MAC, "")) return nil;
    raop_set_dnssd(_raop, _dns);
    raop_set_plist(_raop, "width", w); raop_set_plist(_raop, "height", h);
    raop_set_plist(_raop, "refreshRate", 60); raop_set_plist(_raop, "maxFPS", 60); raop_set_plist(_raop, "overscanned", 0);
    unsigned short tcp[2] = {0}, udp[3] = {0}, port = 0;
    raop_set_tcp_ports(_raop, tcp); raop_set_udp_ports(_raop, udp);
    if (raop_start_httpd(_raop, &port) < 0) return nil;
    raop_set_port(_raop, port);
    return dnssd_register_raop(_dns, port) || dnssd_register_airplay(_dns, port) ? nil : self;
}
// Un fotogramma H.264: pezzi (NAL) separati da 00 00 00 01. VideoToolbox vuole invece la lunghezza davanti a ogni pezzo.
- (void)decode:(uint8_t *)data length:(int)length {
    const uint8_t mark[4] = {0, 0, 0, 1};
    const uint8_t *sets[2] = {0}; // SPS e PPS: descrivono il video, arrivano prima dei fotogrammi chiave
    size_t sizes[2] = {0};
    NSMutableData *body = [NSMutableData dataWithCapacity:length];
    uint8_t *end = data + length, *nal = memmem(data, length, mark, 4);
    while (nal) {
        nal += 4;
        uint8_t *next = memmem(nal, end - nal, mark, 4);
        uint32_t size = (uint32_t)((next ?: end) - nal), big = htonl(size);
        int kind = size ? nal[0] & 31 : 0;
        if (kind == 7 || kind == 8) { sets[kind - 7] = nal; sizes[kind - 7] = size; }
        else if (size) { [body appendBytes:&big length:4]; [body appendBytes:nal length:size]; }
        nal = next;
    }
    if (sets[0] && sets[1]) {
        CMVideoFormatDescriptionRef format = NULL;
        CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, 2, sets, sizes, 4, &format);
        if (format && (!_decoder || !VTDecompressionSessionCanAcceptFormatDescription(_decoder, format))) {
            [self stopDecoder];
            VTDecompressionOutputCallbackRecord out = {Decoded, (__bridge void *)self};
            VTDecompressionSessionCreate(NULL, format, NULL, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}, &out, &_decoder);
            if (_decoder) VTSessionSetProperty(_decoder, kVTDecompressionPropertyKey_RealTime, kCFBooleanTrue);
        }
        if (format) { if (_format) CFRelease(_format); _format = format; }
    }
    if (!_decoder || !body.length) return;
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sample = NULL;
    size_t size = body.length;
    CMBlockBufferCreateWithMemoryBlock(NULL, body.mutableBytes, size, kCFAllocatorNull, NULL, 0, size, 0, &block);
    if (block) CMSampleBufferCreateReady(NULL, block, _format, 1, 0, NULL, 1, &size, &sample);
    if (sample) VTDecompressionSessionDecodeFrame(_decoder, sample, 0, NULL, NULL); // sincrona: body resta valido
    if (sample) CFRelease(sample);
    if (block) CFRelease(block);
}
// Suono e immagini portano la stessa ora di macOS: basta mostrarli tutti alla loro ora più gLater per averli insieme.
// Le immagini però aspettano solo se si sente qualcosa e non stai toccando l'iPad, altrimenti il tocco sembrerebbe lento.
- (void)heard:(const int16_t *)pcm frames:(unsigned)n at:(double)at {
    if (!gSpeaker) return;
    for (unsigned i = 0; i < n * 2; i++) if (abs(pcm[i]) > 30) { _voice = Now(); break; }
    [gNet play:pcm frames:n at:at + gLater];
}
- (void)touched { _touch = Now(); }
// Stai usando il mouse o la tastiera del Mac sullo schermo dell'iPad: vale come un tocco.
- (BOOL)pointed {
    return CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateHIDSystemState, kCGAnyInputEventType) < 2 &&
        CGRectContainsPoint(CGDisplayBounds([self display]), Pointer());
}
// Il fotogramma più recente fra quelli in fila la cui ora è passata; i più vecchi si saltano. Va rilasciato.
- (CVPixelBufferRef)take:(double)until {
    CVPixelBufferRef image = NULL;
    int n = 0;
    @synchronized(self) {
        for (; n < _count && _line[n].at <= until; n++) { CVPixelBufferRelease(image); image = _line[n].image; }
        memmove(_line, _line + n, (_count -= n) * sizeof *_line);
    }
    return image;
}
- (void)stopDecoder {
    if (!_decoder) return;
    VTDecompressionSessionInvalidate(_decoder);
    CFRelease(_decoder);
    _decoder = NULL;
}
- (CGDirectDisplayID)display {
    CGDirectDisplayID ids[16];
    uint32_t n = 0;
    CGGetOnlineDisplayList(16, ids, &n);
    for (uint32_t i = 0; i < n; i++) // 'aapl': lo schermo creato da AirPlay
        if (CGDisplayVendorNumber(ids[i]) == 'aapl' && CGDisplayPixelsWide(ids[i]) == _w && CGDisplayPixelsHigh(ids[i]) == _h) return ids[i];
    return 0;
}
- (NSScreen *)screen {
    for (NSScreen *s in NSScreen.screens) if ([s.deviceDescription[@"NSScreenNumber"] unsignedIntValue] == [self display]) return s;
    return nil;
}
- (CGPoint)origin { return CGDisplayBounds([self display]).origin; }
- (BOOL)fits:(unsigned)w height:(unsigned)h { return _w == w && _h == h; }
// L'iPad è stato girato. macOS legge la misura solo quando si collega: lo si scollega, e il ricevitore resta già nell'elenco.
- (void)turnTo:(unsigned)w height:(unsigned)h {
    raop_set_plist(_raop, "width", w); raop_set_plist(_raop, "height", h);
    raop_remove_known_connections(_raop);
    for (int i = 0; i < 60 && (_running || [self display]); i++) usleep(50000);
    CVPixelBufferRelease([self take:INFINITY]); CVPixelBufferRelease(_shown);
    _shown = NULL;
    free(_model);
    _model = calloc(w * h, 4);
    _w = w; _h = h; _rough = CGRectNull; _lastFrame = 0;
    if (getenv("IPAD2_LOG")) fprintf(stderr, "Girato: %ux%u\n", w, h);
}
- (void)wake { dispatch_semaphore_signal(_ready); }
- (void)redrawAll { _whole = YES; dispatch_semaphore_signal(_ready); }

- (NSData *)jpeg:(Box)z quality:(double)q {
    size_t stride = _w * 4;
    CGDataProviderRef data = CGDataProviderCreateWithData(NULL, _model + z.y0 * stride + z.x0 * 4, stride * (z.y1 - z.y0 - 1) + (z.x1 - z.x0) * 4, NULL);
    CGImageRef image = CGImageCreate(z.x1 - z.x0, z.y1 - z.y0, 8, 32, stride, _srgb, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little, data, NULL, false, kCGRenderingIntentDefault);
    NSMutableData *jpeg = [NSMutableData data];
    CGImageDestinationRef out = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)jpeg, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(out, image, (__bridge CFDictionaryRef)@{(id)kCGImageDestinationLossyCompressionQuality : @(q)});
    CGImageDestinationFinalize(out);
    CFRelease(out); CGImageRelease(image); CGDataProviderRelease(data);
    return jpeg;
}
// JavaScript che aggiorna la pagina: eventuale spostamento (dy) e poi le zone nuove, tutto in un colpo solo.
- (NSString *)update:(Delta)d quality:(double)q blobs:(NSMutableData *)blobs {
    NSMutableString *js = [NSMutableString stringWithFormat:@"U([%d,%d,%d,%d,%d]", d.moved.x0, d.moved.y0, d.moved.x1 - d.moved.x0, d.moved.y1 - d.moved.y0, d.dy];
    for (int i = 0; i < d.count; i++) {
        Box z = d.zones[i];
        NSData *jpeg = [self jpeg:z quality:q];
        if (blobs) [js appendFormat:@",%d,%d,[%lu,%lu]", z.x0, z.y0, blobs.length, jpeg.length];
        else [js appendFormat:@",%d,%d,'%@'", z.x0, z.y0, [jpeg base64EncodedStringWithOptions:0]];
        [blobs appendData:jpeg];
    }
    [js appendString:@")"];
    return js;
}
- (void)model:(CVPixelBufferRef)frame delta:(Delta)d {
    if (CVPixelBufferGetWidth(frame) != _w || CVPixelBufferGetHeight(frame) != _h) return;
    CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    Apply(_model, _w * 4, (Pixels){CVPixelBufferGetBaseAddress(frame), CVPixelBufferGetBytesPerRow(frame)}, d);
    CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
}
// nil se non cambia nulla per un secondo, o se la pagina ha gesti da consegnare.
- (NSString *)nextUpdate:(NSMutableData *)blobs lead:(double)lead {
    int w = _w, h = _h, screen = w * h;
    BOOL waiting;
    @synchronized(self) { waiting = _count > 0; }
    // Il ritocco va a strisce: tutto insieme occuperebbe il Wi-Fi anche per mezzo secondo, e le novità dovrebbero aspettare.
    if (!CGRectIsNull(_rough) && CFAbsoluteTimeGetCurrent() - _lastBig > 0.25 && (!waiting || _turn)) {
        _turn = NO;
        CGRect r, rest;
        CGRectDivide(_rough, &r, &rest, MAX(1, (int)(screen / 8 / _rough.size.width / B)) * B, CGRectMinYEdge);
        _rough = CGRectIsEmpty(rest) ? CGRectNull : rest;
        Delta d = {.count = 1, .zones = {{r.origin.x, r.origin.y, CGRectGetMaxX(r), CGRectGetMaxY(r)}}};
        if (_shown) [self model:_shown delta:d]; // l'ultimo fotogramma è più pulito di quello mandato in fretta
        return [self update:d quality:FINE blobs:blobs];
    }
    double pause = _shown || !CGRectIsNull(_rough) ? 0.1 : 1, now = Now(), until = INFINITY;
    if (gSpeaker && now - _voice < 0.6 && now - _touch > 2 && ![self pointed]) {
        until = now - gLater + lead; // lead: quanto ci mette un'immagine ad arrivare ed essere disegnata
        @synchronized(self) { if (_count) pause = MIN(pause, MAX(0, _line[0].at - until)); }
    }
    BOOL settle = dispatch_semaphore_wait(_ready, dispatch_time(DISPATCH_TIME_NOW, pause * NSEC_PER_SEC)) != 0;
    CVPixelBufferRef next = [self take:until + Now() - now];
    _turn = YES;
    if (next) settle = NO;
    else if (settle && (pause < 0.1 || !_shown || CFAbsoluteTimeGetCurrent() - _lastFrame < 0.25)) return nil;
    CVPixelBufferRef frame = _shown;
    if (settle) _shown = NULL; // il ritocco si fa una volta sola
    else if (next) { CVPixelBufferRelease(_shown); frame = _shown = next; }
    else if (!_whole || !_lastFrame) return nil; // un gesto, un fotogramma che deve ancora aspettare, o lo schermo nuovo ancora vuoto
    Delta d = {.count = 1, .zones = {{0, 0, w, h}}};
    BOOL later = settle; // differenze minime: se riguardano tanto schermo bastano le strisce
    if (frame && CVPixelBufferGetWidth(frame) == w && CVPixelBufferGetHeight(frame) == h) {
        if (!settle) _lastFrame = CFAbsoluteTimeGetCurrent();
        CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
        Pixels cur = {CVPixelBufferGetBaseAddress(frame), CVPixelBufferGetBytesPerRow(frame)};
        Pixels old = {_model, w * 4};
        Box all = {0, 0, w, h};
        if (!_whole) d = Compare(old, cur, w, h, all, settle ? STILL : MOVING);
        BOOL young = _lastFrame - _fresh < 1;
        if (settle) _dirty = NO;
        if (!settle && !_whole && Covered(d) > (young ? screen / 16 : screen / 4)) {
            Delta sharp = Compare(old, cur, w, h, all, SOFT);
            BOOL net = Used(sharp) > screen / 8;
            later = _dirty && !young && !net;
            _dirty = young && !net;
            if (_dirty) d = Used(sharp) * 8 < Covered(sharp) ? (Delta){.count = 0} : sharp; // solo ciò che è cambiato davvero, non blocchi sparsi: il resto lo portano le strisce
            if (net && _lastFrame - _net > 0.2) _fresh = _lastFrame;
            if (net) _net = _lastFrame;
        }
        Apply(_model, w * 4, cur, d);
        CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    }
    if (settle) CVPixelBufferRelease(frame);
    _whole = NO;
    if (!d.count && !d.dy) return nil;
    double q = FINE;
    BOOL big = Covered(d) > screen / 4;
    if (big && !later) { // prima di tutto in fretta; nitido appena si ferma
        q = _fresh == _lastFrame ? QUICK : ROUGH;
        _lastBig = CFAbsoluteTimeGetCurrent();
    }
    if (big) for (int i = 0; i < d.count; i++)
        _rough = CGRectUnion(_rough, CGRectMake(d.zones[i].x0, d.zones[i].y0, d.zones[i].x1 - d.zones[i].x0, d.zones[i].y1 - d.zones[i].y0));
    if (d.dy && !CGRectIsNull(_rough)) // la parte sgranata può essersi spostata con lo scorrimento
        _rough = CGRectUnion(_rough, CGRectMake(d.moved.x0, d.moved.y0, d.moved.x1 - d.moved.x0, d.moved.y1 - d.moved.y0));
    return big && later && !d.dy ? nil : [self update:d quality:q blobs:blobs];
}
// Prova: pagina nuova, video che si ripulisce, un pulsante, uno scorrimento. Rifà ciò che fa l'iPad con ogni aggiornamento:
// alla fine deve vedersi l'ultimo fotogramma, nitido come mandato intero, senza aver spedito la stessa pagina più volte.
- (BOOL)check {
    int w = _w, h = _h;
    size_t row = w * 4;
    NSMutableData *shown = [NSMutableData dataWithLength:row * h], *blobs = [NSMutableData data];
    CGContextRef ipad = CGBitmapContextCreate(shown.mutableBytes, w, h, 8, row, _srgb, kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    void (^draw)(NSData *, int, int) = ^(NSData *jpeg, int x, int y) {
        CGImageSourceRef from = CGImageSourceCreateWithData((__bridge CFDataRef)jpeg, NULL);
        CGImageRef i = CGImageSourceCreateImageAtIndex(from, 0, NULL);
        CGContextDrawImage(ipad, CGRectMake(x, h - y - (int)CGImageGetHeight(i), CGImageGetWidth(i), CGImageGetHeight(i)), i);
        CGImageRelease(i); CFRelease(from);
    };
    double (^off)(const uint8_t *) = ^(const uint8_t *now) { // scarto medio del blocco peggiore
        double worst = 0;
        for (int by = 0; by + B <= h; by += B) for (int bx = 0; bx + B <= w; bx += B) {
            int sum = 0;
            for (int y = by; y < by + B; y++) for (int x = bx * 4; x < (bx + B) * 4; x++) if (x % 4 < 3) sum += abs(now[y * row + x] - ((uint8_t *)shown.bytes)[y * row + x]);
            worst = MAX(worst, sum / (3. * B * B));
        }
        return worst;
    };
    NSMutableData *page = [NSMutableData dataWithLength:row * h];
    uint32_t *px = page.mutableBytes;
    void (^text)(int, int) = ^(int from, int to) {
        for (int y = from; y < to; y++) for (int x = 0; x < w; x++) px[y * w + x] = y % 16 < 11 && random() % 3 == 0 ? 0x303030 : 0xf4f4f4;
    };
    srandom(1);
    text(0, h);
    size_t sent = 0;
    double start = Now();
    for (int n = 0; n < 200; n++) { // 60 al secondo; gli ultimi 0,5 s macOS non manda niente
        if (n == 12) { text(0, h); sent = 0; }
        if (n == 30) for (int y = 320; y < 384; y++) for (int x = 400; x < 600; x++) px[y * w + x] = 0;
        if (n > 90 && n < 105) { memmove(px, px + 24 * w, row * (h - 24)); text(h - 24, h); }
        if (n == 90) {
            size_t whole = [self jpeg:(Box){0, 0, w, h} quality:FINE].length;
            printf("pagina nuova: spediti %zu KB, intera ne pesa %zu\n", sent >> 10, whole >> 10);
            if (sent > 2 * whole) return NO;
        }
        CVPixelBufferRef frame = NULL;
        if (n < 170) CVPixelBufferCreate(NULL, w, h, kCVPixelFormatType_32BGRA, NULL, &frame);
        if (frame) {
            CVPixelBufferLockBaseAddress(frame, 0);
            uint8_t *to = CVPixelBufferGetBaseAddress(frame);
            for (int y = 0; y < h; y++) memcpy(to + y * CVPixelBufferGetBytesPerRow(frame), px + y * w, row);
            if (n > 12 && n < 45) for (int k = 0; k < 60000; k++) to[random() % h * CVPixelBufferGetBytesPerRow(frame) + random() % row] ^= n < 27 ? 24 : 6;
            CVPixelBufferUnlockBaseAddress(frame, 0);
            _at = Now();
            Decoded((__bridge void *)self, NULL, 0, 0, frame, kCMTimeInvalid, kCMTimeInvalid);
            CVPixelBufferRelease(frame);
        }
        do {
            NSString *js = [self nextUpdate:blobs lead:0];
            int x, y, wide, high, dy, used = 0;
            const char *c = js.UTF8String;
            if (js && sscanf(c, "U([%d,%d,%d,%d,%d]%n", &x, &y, &wide, &high, &dy, &used) == 5) {
                if (dy) Apply(shown.mutableBytes, row, (Pixels){NULL, 0}, (Delta){.moved = {x, y, x + wide, y + high}, .dy = dy});
                size_t at, length;
                for (c += used; sscanf(c, ",%d,%d,[%zu,%zu]%n", &x, &y, &at, &length, &used) == 4; c += used) draw([blobs subdataWithRange:NSMakeRange(at, length)], x, y);
            }
            sent += blobs.length;
            blobs.length = 0;
        } while (Now() - start < (n + 1) / 60.);
    }
    double got = off(page.bytes);
    memcpy(_model, page.bytes, row * h);
    draw([self jpeg:(Box){0, 0, w, h} quality:FINE], 0, 0);
    double best = off(page.bytes);
    CGContextRelease(ipad);
    printf("immagine finale: scarto %.1f, mandandola intera %.1f\n", got, best);
    return got < best + 1;
}
// Va chiamato: finché il ricevitore è acceso tiene in vita l'oggetto.
- (void)close {
    if (_dns) { dnssd_unregister_airplay(_dns); dnssd_unregister_raop(_dns); }
    if (_raop) raop_destroy(_raop);
    if (_dns) dnssd_destroy(_dns);
    _raop = NULL; _dns = NULL; _running = NO;
    [self stopDecoder];
}
- (void)dealloc {
    if (_format) CFRelease(_format);
    if (_audio) AudioConverterDispose(_audio);
    CVPixelBufferRelease([self take:INFINITY]); CVPixelBufferRelease(_shown); CGColorSpaceRelease(_srgb);
    free(_model);
}
@end

// --- Uscita del suono: macOS la sposta su ogni schermo AirPlay nuovo. Di regola si rimette dov'era ---------------------
static AudioDeviceID gBefore[2]; // uscita normale e dei suoni di sistema, prima dell'iPad

static AudioObjectPropertyAddress Property(AudioObjectPropertySelector k) { return (AudioObjectPropertyAddress){k, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain}; }
static BOOL IsIPad(AudioDeviceID d) {
    CFStringRef name = NULL;
    UInt32 size = sizeof name;
    AudioObjectPropertyAddress title = Property(kAudioObjectPropertyName);
    AudioObjectGetPropertyData(d, &title, 0, NULL, &size, &name);
    return [CFBridgingRelease(name) isEqual:@NAME];
}
static void CheckOutputs(void) {
    AudioDeviceID ipad = 0;
    if (gSpeaker) {
        AudioDeviceID all[64];
        UInt32 size = sizeof all;
        AudioObjectPropertyAddress list = Property(kAudioHardwarePropertyDevices);
        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &list, 0, NULL, &size, all)) return;
        for (UInt32 i = 0; i < size / sizeof *all; i++) if (IsIPad(all[i])) ipad = all[i];
    }
    for (int k = 0; k < 2; k++) {
        AudioObjectPropertyAddress which = Property(k ? kAudioHardwarePropertyDefaultSystemOutputDevice : kAudioHardwarePropertyDefaultOutputDevice);
        AudioDeviceID now = 0;
        UInt32 size = sizeof now;
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &which, 0, NULL, &size, &now);
        BOOL there = IsIPad(now);
        if (!there) gBefore[k] = now;
        AudioDeviceID want = gSpeaker ? ipad : gBefore[k];
        if (want && there != gSpeaker) AudioObjectSetPropertyData(kAudioObjectSystemObject, &which, 0, NULL, sizeof want, &want);
    }
}
static void KeepAudio(void) {
    for (int k = 0; k < 2; k++) {
        AudioObjectPropertyAddress which = Property(k ? kAudioHardwarePropertyDefaultSystemOutputDevice : kAudioHardwarePropertyDefaultOutputDevice);
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &which, dispatch_get_main_queue(), ^(UInt32 n, const AudioObjectPropertyAddress *changed) {
            if (!gSpeaker) CheckOutputs(); // con il suono sull'iPad resta libero di sceglierne un'altra dal menu di macOS
        });
    }
    CheckOutputs();
}
static void UseSpeaker(BOOL ipad) {
    if (gSpeaker == ipad) return;
    gSpeaker = ipad;
    dispatch_async(dispatch_get_main_queue(), ^{ CheckOutputs(); });
}

// --- Collegamento: preme «iPad 2» in Duplica schermo al posto tuo (Apple riserva a sé il comando diretto) -------------
static NSString *Text(AXUIElementRef e) {
    NSMutableString *all = [NSMutableString string];
    for (NSString *k in @[@"AXIdentifier", @"AXTitle", @"AXDescription", @"AXValue"]) {
        CFTypeRef v = NULL;
        AXUIElementCopyAttributeValue(e, (__bridge CFStringRef)k, &v);
        [all appendFormat:@"%@|", CFBridgingRelease(v) ?: @""];
    }
    return all;
}
static NSArray *Children(AXUIElementRef e, CFStringRef attribute) {
    CFTypeRef v = NULL;
    AXUIElementCopyAttributeValue(e, attribute, &v);
    id list = CFBridgingRelease(v);
    return [list isKindOfClass:NSArray.class] ? list : list ? @[list] : @[];
}
// Primo elemento premibile il cui testo contiene uno dei nomi.
static id Find(id root, NSArray *names, int depth) {
    NSString *text = Text((__bridge AXUIElementRef)root);
    CFArrayRef actions = NULL;
    AXUIElementCopyActionNames((__bridge AXUIElementRef)root, &actions);
    if ([CFBridgingRelease(actions) containsObject:@"AXPress"])
        for (NSString *n in names) if ([text rangeOfString:n options:NSCaseInsensitiveSearch].length) return root;
    if (depth) for (id c in Children((__bridge AXUIElementRef)root, kAXChildrenAttribute)) {
        id hit = Find(c, names, depth - 1);
        if (hit) return hit;
    }
    return nil;
}
static BOOL Press(id e) { return e && !AXUIElementPerformAction((__bridge AXUIElementRef)e, kAXPressAction); }

static NSArray *PartsOf(NSArray *apps, CFStringRef attribute) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in apps) for (NSRunningApplication *a in [NSRunningApplication runningApplicationsWithBundleIdentifier:name]) {
        id app = CFBridgingRelease(AXUIElementCreateApplication(a.processIdentifier));
        [all addObjectsFromArray:Children((__bridge AXUIElementRef)app, attribute)];
    }
    return all;
}
// Il pannello aperto dalla barra dei menu. Solo quello: MenuBarAgent espone anche i menu delle altre app.
static NSArray *Panel(void) { return PartsOf(@[@"com.apple.controlcenter"], kAXWindowsAttribute); }
static id FindIn(NSArray *roots, NSArray *names, int depth) {
    for (id root in roots) {
        id hit = Find(root, names, depth);
        if (hit) return hit;
    }
    return nil;
}
static Screen *gScreen; // resta acceso se l'iPad si assenta un attimo: ricollegarlo vuol dire riaprire il pannello di macOS

static void ConnectDisplay(void) {
    id opener = FindIn(PartsOf(@[@"com.apple.MenuBarAgent", @"com.apple.controlcenter"], CFSTR("AXExtrasMenuBar")), @[@"menuextra.controlcenter"], 3); // il primo da macOS 27
    if (!Press(opener)) return;
    BOOL module = NO, done = NO;
    for (int i = 0; i < 60 && !done && !gScreen.running; i++) { // macOS può metterci qualche secondo a scoprire il ricevitore
        usleep(150000);
        done = Press(FindIn(Panel(), @[@MAC], 16));
        if (!done && !module) module = Press(FindIn(Panel(), @[@"screen-mirroring"], 16));
    }
    // Esc richiude prima i dettagli e poi il pannello. Va solo al Centro di Controllo, non all'app che stai usando
    pid_t center = [NSRunningApplication runningApplicationsWithBundleIdentifier:@"com.apple.controlcenter"].firstObject.processIdentifier;
    for (int i = 0; i < 6 && Panel().count; i++) {
        for (int down = 1; down >= 0; down--) {
            CGEventRef e = CGEventCreateKeyboardEvent(NULL, 53, down);
            CGEventPostToPid(center, e);
            CFRelease(e);
        }
        usleep(400000);
    }
    for (int i = 0; done && i < 150 && !gScreen.running; i++) usleep(100000); // il collegamento vero e proprio
}

// --- Schermata iniziale: via Wi-Fi l'iPad mostra poche app grandi; quella scelta lo riempie --------------------------
static NSPanel *gHome;
static volatile BOOL gBack;     // va mostrata appena c'è lo schermo dell'iPad
static pid_t gFront;            // app aperta da qui
static id gWindow;              // la sua finestra, se l'hai scelta fra quelle già aperte
static NSArray *gOpen;          // finestre fra cui scegliere: [app, finestra o NSNull, titolo]
static double gVisible;         // altezza libera sopra la tastiera dell'iPad; 0 se è chiusa
static NSMutableArray *gMoved;  // [finestra, riquadro di prima, se era a tutto schermo]: si rimettono a posto alla fine
static dispatch_queue_t Desk(void) { // Accessibilità può bloccare per secondi: mai dal thread che disegna
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("finestre", 0); gMoved = [NSMutableArray array]; });
    return q;
}
static NSArray *HomeApps(void) {
    NSArray *chosen = [NSUserDefaults.standardUserDefaults arrayForKey:@"apps"];
    if (chosen) return chosen;
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *name in @[@"org.mozilla.firefox", @"com.apple.Safari", @"com.anthropic.claudefordesktop", @"net.whatsapp.WhatsApp", @"ru.keepcoder.Telegram", @"com.spotify.client"]) {
        NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:name];
        if (app) [found addObject:app.path];
    }
    return found;
}
static NSButton *Tile(NSString *title, NSImage *image, SEL action) {
    NSButton *b = [NSButton buttonWithTitle:title image:image ?: [NSImage new] target:NSApp.delegate action:action];
    b.bordered = NO;
    b.imagePosition = image ? NSImageAbove : NSNoImage;
    b.imageScaling = NSImageScaleNone;
    NSMutableParagraphStyle *line = [NSMutableParagraphStyle new];
    line.alignment = NSTextAlignmentCenter;
    line.lineBreakMode = NSLineBreakByTruncatingTail;
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:16],
        NSForegroundColorAttributeName : NSColor.whiteColor, NSParagraphStyleAttributeName : line}];
    b.contentTintColor = NSColor.whiteColor;
    return b;
}
// Riempie l'iPad: in alto i comandi [titolo, simbolo, azione], al centro i riquadri, in basso una riga di aiuto.
static void ShowPanel(NSArray *commands, NSArray<NSButton *> *tiles, NSString *help) {
    NSScreen *screen = [gScreen screen];
    if (!screen) return;
    if (!gHome) {
        gHome = [[NSPanel alloc] initWithContentRect:screen.frame styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:NO];
        gHome.level = NSFloatingWindowLevel;
        gHome.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorStationary;
        gHome.hidesOnDeactivate = NO;
        gHome.animationBehavior = NSWindowAnimationBehaviorNone;
        gHome.releasedWhenClosed = NO;
        gHome.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
        gHome.backgroundColor = [NSColor colorWithWhite:0.11 alpha:1];
    }
    NSSize all = screen.frame.size;
    NSView *view = [[NSView alloc] initWithFrame:(NSRect){{0, 0}, all}];
    NSButton *outside = Tile(@"", nil, @selector(hideHome:));
    outside.frame = view.bounds;
    outside.accessibilityLabel = L(@"Chiudi la schermata iniziale", @"Close the home screen");
    [view addSubview:outside];
    double wide = MIN(230, (all.width - 40) / commands.count), x = (all.width - wide * commands.count) / 2;
    for (NSArray *c in commands) {
        NSButton *b = Tile([@" " stringByAppendingString:c[0]], Symbol(c[1], 20, NSFontWeightRegular), NSSelectorFromString(c[2]));
        b.imagePosition = NSImageLeading;
        b.imageHugsTitle = YES;
        b.wantsLayer = YES;
        b.layer.backgroundColor = [NSColor colorWithWhite:1 alpha:0.12].CGColor;
        b.layer.cornerRadius = 14;
        b.frame = NSMakeRect(x + 8, all.height - 100, wide - 16, 56);
        [view addSubview:b];
        x += wide;
    }
    int n = (int)tiles.count, columns = MAX(1, MIN(n, (int)(all.width / (n > 12 ? 150 : 220)))), rows = MAX(1, (n + columns - 1) / columns);
    double w = MIN(200, all.width / columns), h = MIN(190, (all.height - 180) / rows), left = (all.width - columns * w) / 2, top = (all.height - 50 + rows * h) / 2;
    for (int i = 0; i < n; i++) {
        tiles[i].image.size = NSMakeSize(MIN(112, h - 50), MIN(112, h - 50));
        tiles[i].frame = NSMakeRect(left + i % columns * w + 5, top - (i / columns + 1) * h, w - 10, h);
        [view addSubview:tiles[i]];
    }
    NSTextField *note = [NSTextField labelWithString:help];
    note.textColor = NSColor.secondaryLabelColor;
    note.alignment = NSTextAlignmentCenter;
    note.frame = NSMakeRect(0, 24, all.width, 20);
    [view addSubview:note];
    gHome.contentView = view;
    [gHome setFrame:screen.frame display:YES];
    [gHome orderFrontRegardless];
}
static void ShowHome(void) {
    NSMutableArray *tiles = [NSMutableArray array];
    for (NSString *path in HomeApps()) {
        NSButton *b = Tile([NSFileManager.defaultManager displayNameAtPath:path].stringByDeletingPathExtension, [NSWorkspace.sharedWorkspace iconForFile:path], @selector(openTile:));
        b.identifier = path;
        b.menu = [NSMenu new];
        [b.menu addItemWithTitle:L(@"Togli da qui", @"Remove from here") action:@selector(removeTile:) keyEquivalent:@""].representedObject = path;
        [tiles addObject:b];
    }
    ShowPanel(@[@[L(@"Aggiungi app", @"Add app"), @"plus", @"addTile:"], @[L(@"Finestre aperte", @"Open windows"), @"macwindow.on.rectangle", @"listOpen:"],
        @[L(@"Secondo monitor", @"Second monitor"), @"display", @"monitorOnly:"]], tiles, L(@"Tieni premuta un'app per toglierla.", @"Touch and hold an app to remove it."));
}
// Da chiamare quando lo schermo dell'iPad se ne va, o macOS la sposterebbe su quello del Mac.
static void HideHome(void) {
    dispatch_sync(dispatch_get_main_queue(), ^{
        gBack = gBack || gHome.visible;
        [gHome orderOut:nil];
    });
}
static void ShowOpen(void) {
    NSMutableArray *tiles = [NSMutableArray array];
    for (NSArray *o in gOpen) {
        NSButton *b = Tile(o[2], [((NSRunningApplication *)o[0]).icon copy], @selector(pickOpen:));
        b.tag = tiles.count;
        [tiles addObject:b];
    }
    ShowPanel(@[@[L(@"Indietro", @"Back"), @"chevron.left", @"showHome:"]], tiles, L(@"Scegli cosa portare sull'iPad. Alla fine torna al suo posto sul Mac.", @"Choose what to bring to the iPad. It goes back to its place on the Mac at the end."));
}
// Le app aperte; quelle con più finestre una volta per finestra, con il suo titolo. Da Desk().
static NSArray *OpenWindows(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSRunningApplication *a in NSWorkspace.sharedWorkspace.runningApplications) {
        if (a.activationPolicy != NSApplicationActivationPolicyRegular || a.processIdentifier == getpid() || !a.bundleURL) continue;
        id app = CFBridgingRelease(AXUIElementCreateApplication(a.processIdentifier));
        AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, 0.5); // un'app bloccata non deve bloccare l'elenco
        NSMutableArray *titled = [NSMutableArray array];
        for (id w in Children((__bridge AXUIElementRef)app, kAXWindowsAttribute)) {
            CFTypeRef title = NULL;
            AXUIElementCopyAttributeValue((__bridge AXUIElementRef)w, kAXTitleAttribute, &title);
            NSString *t = CFBridgingRelease(title);
            if ([t isKindOfClass:NSString.class] && t.length) [titled addObject:@[a, w, t]];
        }
        if (titled.count > 1) [all addObjectsFromArray:titled];
        else [all addObject:@[a, NSNull.null, a.localizedName ?: @""]];
    }
    return [all sortedArrayUsingComparator:^(NSArray *p, NSArray *q) {
        NSComparisonResult c = [((NSRunningApplication *)p[0]).localizedName localizedStandardCompare:((NSRunningApplication *)q[0]).localizedName];
        return c ?: [p[2] localizedStandardCompare:q[2]];
    }];
}

static CGRect Frame(AXUIElementRef w) {
    CGRect r = CGRectNull;
    CFTypeRef p = NULL, z = NULL;
    AXUIElementCopyAttributeValue(w, kAXPositionAttribute, &p);
    AXUIElementCopyAttributeValue(w, kAXSizeAttribute, &z);
    if (p && z) { r = CGRectZero; AXValueGetValue(p, kAXValueTypeCGPoint, &r.origin); AXValueGetValue(z, kAXValueTypeCGSize, &r.size); }
    if (p) CFRelease(p);
    if (z) CFRelease(z);
    return r;
}
static void SetFrame(AXUIElementRef w, CGRect r) {
    id p = CFBridgingRelease(AXValueCreate(kAXValueTypeCGPoint, &r.origin)), z = CFBridgingRelease(AXValueCreate(kAXValueTypeCGSize, &r.size));
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, (__bridge CFTypeRef)p); // prima lo schermo giusto, o macOS limita la misura
    AXUIElementSetAttributeValue(w, kAXSizeAttribute, (__bridge CFTypeRef)z);
    AXUIElementSetAttributeValue(w, kAXPositionAttribute, (__bridge CFTypeRef)p);
}
// Spazio per la finestra sull'iPad, contato dall'alto come fa Accessibilità.
static CGRect Room(void) {
    __block CGRect r = CGRectNull;
    dispatch_sync(dispatch_get_main_queue(), ^{
        NSScreen *s = [gScreen screen];
        if (!s) return;
        double zero = NSMaxY(NSScreen.screens[0].frame);
        r = s.visibleFrame;
        r.origin.y = zero - NSMaxY(s.visibleFrame);
        if (gVisible) r.size.height = gVisible - (NSMaxY(s.frame) - NSMaxY(s.visibleFrame));
    });
    return r;
}
static BOOL Flag(AXUIElementRef w, CFStringRef name) {
    CFTypeRef v = NULL;
    AXUIElementCopyAttributeValue(w, name, &v);
    return [CFBridgingRelease(v) isEqual:@YES];
}
// Mette sull'iPad la finestra dell'app aperta. Da Desk(). seconds: quanto aspettare che la finestra compaia.
static void Fill(double seconds) {
    id app = gFront ? CFBridgingRelease(AXUIElementCreateApplication(gFront)) : nil;
    for (double t = 0; app && t <= seconds; t += 0.2) {
        if (gWindow && CGRectIsNull(Frame((__bridge AXUIElementRef)gWindow))) gWindow = nil; // nel frattempo l'hai chiusa
        id w = gWindow;
        if (!w) for (NSString *k in @[@"AXFocusedWindow", @"AXMainWindow", @"AXWindows"]) if ((w = Children((__bridge AXUIElementRef)app, (__bridge CFStringRef)k).firstObject)) break;
        CGRect room = Room();
        if (CGRectIsNull(room)) return;
        if (!w) { usleep(200000); continue; }
        AXUIElementRef window = (__bridge AXUIElementRef)w;
        BOOL full = Flag(window, CFSTR("AXFullScreen"));
        if (full) { AXUIElementSetAttributeValue(window, CFSTR("AXFullScreen"), kCFBooleanFalse); sleep(1); }
        if (Flag(window, kAXMinimizedAttribute)) AXUIElementSetAttributeValue(window, kAXMinimizedAttribute, kCFBooleanFalse);
        BOOL known = NO;
        for (NSArray *m in gMoved) known = known || CFEqual((__bridge CFTypeRef)m[0], window);
        if (!known) [gMoved addObject:@[w, [NSValue valueWithRect:Frame(window)], @(full)]];
        SetFrame(window, room);
        if (seconds) dispatch_async(dispatch_get_main_queue(), ^{ [gHome orderOut:nil]; }); // aperta adesso, non risistemata
        return;
    }
}
static void PutBack(void) {
    dispatch_async(dispatch_get_main_queue(), ^{ [gHome orderOut:nil]; gBack = NO; });
    dispatch_async(Desk(), ^{
        for (NSArray *m in gMoved) {
            SetFrame((__bridge AXUIElementRef)m[0], [m[1] rectValue]);
            if ([m[2] boolValue]) AXUIElementSetAttributeValue((__bridge AXUIElementRef)m[0], CFSTR("AXFullScreen"), kCFBooleanTrue);
        }
        [gMoved removeAllObjects];
        gFront = 0;
        gWindow = nil;
        gVisible = 0;
    });
}
static void Type(unsigned c) {
    CGKeyCode key = c == 8 ? 51 : c == 13 ? 36 : c == 32 ? 49 : 0;
    UniChar u[2] = {c, 0};
    if (c > 0xffff) { u[0] = 0xd800 + ((c - 0x10000) >> 10); u[1] = 0xdc00 + ((c - 0x10000) & 0x3ff); }
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(NULL, key, down);
        if (!key) CGEventKeyboardSetUnicodeString(e, c > 0xffff ? 2 : 1, u);
        CGEventSetFlags(e, 0);
        CGEventPost(kCGHIDEventTap, e);
        CFRelease(e);
    }
}

// --- Tocchi sull'iPad -> mouse del Mac ------------------------------------------------------
static const char *gClose; // gesto che chiude quello in corso, se il collegamento cade a metà

// I tasti che la tastiera dell'iPad non ha. c, v e z si cercano nella tastiera del Mac: sulle AZERTY e QWERTZ stanno altrove,
// e al posto di Annulla si chiuderebbe la finestra.
static CGKeyCode gKeys[] = {53, 48, 123, 125, 126, 124, 8, 9, 6}; // Esc Tab ← ↓ ↑ → c v z
static void FindKeys(void) { // shortcut: solo all'avvio; se cambi tastiera mentre l'app è aperta va riaperta
    TISInputSourceRef source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource();
    CFDataRef layout = source ? TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) : NULL;
    for (CGKeyCode key = 0; layout && key < 50; key++) {
        UInt32 dead = 0;
        UniCharCount n = 0;
        UniChar u[4] = {0};
        UCKeyTranslate((const UCKeyboardLayout *)CFDataGetBytePtr(layout), key, kUCKeyActionDisplay, 0, LMGetKbdType(), kUCKeyTranslateNoDeadKeysMask, &dead, 4, &n, u);
        for (int i = 0; i < 3; i++) if (n == 1 && u[0] == "cvz"[i]) gKeys[6 + i] = key;
    }
    if (source) CFRelease(source);
}
static void Strike(int i) {
    if (i < 0 || i >= sizeof gKeys / sizeof *gKeys) return;
    for (int down = 1; down >= 0; down--) {
        CGEventRef e = CGEventCreateKeyboardEvent(NULL, gKeys[i], down);
        CGEventSetFlags(e, i > 5 ? kCGEventFlagMaskCommand : 0);
        CGEventPost(kCGHIDEventTap, e);
        CFRelease(e);
    }
}
// --- «Indietro»: ogni app lo dichiara nei suoi menu, e lo spegne quando non c'è dove tornare. Tutto da Desk() ----------
static volatile BOOL gBackward; // c'è dove tornare: il pulsante sull'iPad si vede
static id BackItem(void) {      // voce di menu dell'app davanti, se la sua finestra è sull'iPad e non c'è la schermata iniziale
    static pid_t pid;
    static id item;
    static int looks;
    __block pid_t now = 0;
    dispatch_sync(dispatch_get_main_queue(), ^{ if (!gHome.visible) now = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier; });
    if (!now || now == getpid()) return nil;
    id app = CFBridgingRelease(AXUIElementCreateApplication(now));
    AXUIElementSetMessagingTimeout((__bridge AXUIElementRef)app, 0.5);
    id window = Children((__bridge AXUIElementRef)app, kAXFocusedWindowAttribute).firstObject;
    CGRect r = window ? Frame((__bridge AXUIElementRef)window) : CGRectNull;
    if (CGRectIsNull(r) || !CGRectContainsPoint(CGDisplayBounds([gScreen display]), CGPointMake(CGRectGetMidX(r), CGRectGetMidY(r)))) return nil;
    CFTypeRef alive = NULL;
    if (item && now == pid && !AXUIElementCopyAttributeValue((__bridge AXUIElementRef)item, kAXEnabledAttribute, &alive)) { CFRelease(alive); return item; }
    if (now != pid) looks = 0;
    pid = now;
    item = nil;
    if (looks++ > 2) return nil; // qualche app, come Firefox, riempie i menu solo dopo che qualcuno li ha guardati
    NSSet *names = [NSSet setWithArray:@[@"Back", @"Indietro", @"Zurück", @"Précédent", @"Atrás", @"Voltar"]]; // o ⌘[, che macOS però cambia con la tastiera
    for (id bar in Children((__bridge AXUIElementRef)app, kAXMenuBarAttribute)) for (id m in Children((__bridge AXUIElementRef)bar, kAXChildrenAttribute))
        for (id list in Children((__bridge AXUIElementRef)m, kAXChildrenAttribute)) for (id i in Children((__bridge AXUIElementRef)list, kAXChildrenAttribute)) {
            CFArrayRef v = NULL;
            AXUIElementCopyMultipleAttributeValues((__bridge AXUIElementRef)i, (__bridge CFArrayRef)@[(id)kAXTitleAttribute, (id)kAXMenuItemCmdCharAttribute], 0, &v);
            NSArray *both = CFBridgingRelease(v);
            if (both.count == 2 && ([names containsObject:both[0]] || [both[1] isEqual:@"["])) return item = i;
        }
    return nil;
}
static void LookBack(void) {
    id item = BackItem();
    BOOL yes = item && Flag((__bridge AXUIElementRef)item, kAXEnabledAttribute);
    if (yes != gBackward) { gBackward = yes; [gScreen wake]; }
}
static void LookSoon(void) { // la pagina dopo può metterci un po'
    static const double after[] = {0.3, 1.2, 3};
    for (int i = 0; i < 3; i++) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, after[i] * NSEC_PER_SEC), Desk(), ^{ LookBack(); });
}
static void Scroll(CGPoint p, double dx, double dy, int phase, int momentum) {
    static double rx, ry; // resto sotto il pixel, per non perdere gli scorrimenti lenti
    rx += dx; ry += dy;
    int x = rx, y = ry;
    rx -= x; ry -= y;
    CGEventRef e = CGEventCreateScrollWheelEvent2(NULL, kCGScrollEventUnitPixel, 2, y, x, 0);
    CGEventSetLocation(e, p);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventIsContinuous, 1);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventScrollPhase, phase);
    CGEventSetIntegerValueField(e, kCGScrollWheelEventMomentumPhase, momentum);
    CGEventPost(kCGHIDEventTap, e);
    CFRelease(e);
}
// Tre dita: Mission Control e scrivanie. Con i comandi di macOS: dalla versione 27 gli eventi da trackpad simulati sono ignorati.
static void ThreeFingers(int way) {
    if (way < 3) { // Control + freccia: agisce sullo schermo in cui si trova il puntatore, cioè l'iPad
        CGEventFlags flags = kCGEventFlagMaskControl | kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad;
        for (int down = 1; down >= 0; down--) {
            CGEventRef e = CGEventCreateKeyboardEvent(NULL, way == 1 ? 124 : 123, down); // dita a sinistra = scrivania a destra
            CGEventSetFlags(e, flags);
            CGEventPost(kCGHIDEventTap, e);
            CFRelease(e);
        }
        return;
    }
    BOOL open = NO; // Mission Control aperto = il Dock ha finestre sullo schermo
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)))
        open |= [w[(id)kCGWindowOwnerName] isEqual:@"Dock"];
    if (open != (way == 4)) return;
    static void (*notify)(CFStringRef, int);
    if (!notify) notify = dlsym(RTLD_DEFAULT, "CoreDockSendNotification"); // apre e chiude, 150 ms prima che passando dall'app
    if (notify) notify(CFSTR("com.apple.expose.awake"), 0);
    else [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:@"/System/Applications/Mission Control.app"]];
}
static void Touch(const char *gesture, CGPoint origin) {
    static CGPoint home, last, put = {-1e6, -1e6}; // home: dove stava il puntatore, ci torna a fine gesto. put: dove l'abbiamo messo noi
    static BOOL active;
    static CFAbsoluteTime lastTap;
    static int64_t clicks;
    static int scrolling; // 1 dita sullo schermo, 2 inerzia
    char k; double x, y, a, b;
    if (sscanf(gesture, "%c,%lf,%lf,%lf,%lf", &k, &x, &y, &a, &b) != 5) return;
    if (k == 't') { Type(x); return; }
    if (k == 'h') { dispatch_async(dispatch_get_main_queue(), ^{ gHome.visible ? [gHome orderOut:nil] : ShowHome(); }); LookSoon(); return; }
    if (k == 'k') {
        if (getenv("IPAD2_LOG")) fprintf(stderr, "Tastiera dell'iPad: libero %.0f, innerHeight %.0f\n", x, y);
        dispatch_async(Desk(), ^{ gVisible = x; Fill(0); });
        return;
    }
    if (k == 'q') { Strike(x); return; }
    if (k == 'b') { dispatch_async(Desk(), ^{ id item = BackItem(); if (item) Press(item); }); LookSoon(); return; }
    __block CGPoint p = CGPointMake(origin.x + round(x), origin.y + round(y));
    void (^post)(CGEventType, CGMouseButton) = ^(CGEventType type, CGMouseButton button) {
        CGEventRef e = CGEventCreateMouseEvent(NULL, type, p, button);
        CGEventSetIntegerValueField(e, kCGMouseEventClickState, clicks);
        CGEventPost(kCGHIDEventTap, e);
        CFRelease(e);
        put = p;
    };
    if (!active) {
        if (k == 'e') return;
        CGPoint now = Pointer();
        if (hypot(now.x - put.x, now.y - put.y) >= 3) home = now; // altrimenti è ancora dove l'aveva lasciato un gesto
        active = YES;
        post(kCGEventMouseMoved, kCGMouseButtonLeft);
    }
    if (k == 'c' || k == 'd') {
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        clicks = t - lastTap < 0.45 && hypot(p.x - last.x, p.y - last.y) < 25 ? clicks + 1 : 1; // doppio tocco = doppio clic
        lastTap = t; last = p;
    }
    if (k == 'c' || k == 'd') { post(kCGEventLeftMouseDown, kCGMouseButtonLeft); gClose = "u,0,0,0,0"; }
    if (k == 'm') post(kCGEventLeftMouseDragged, kCGMouseButtonLeft);
    if (k == 'c' || k == 'u') post(kCGEventLeftMouseUp, kCGMouseButtonLeft);
    if (k == 'r') { clicks = 1; post(kCGEventRightMouseDown, kCGMouseButtonRight); post(kCGEventRightMouseUp, kCGMouseButtonRight); }
    if (k == 's') { Scroll(put, a, b, scrolling ? kCGScrollPhaseChanged : kCGScrollPhaseBegan, 0); scrolling = 1; gClose = "e,0,0,0,0"; }
    if (k == 'i') {
        if (scrolling == 1) Scroll(put, 0, 0, kCGScrollPhaseEnded, 0);
        Scroll(put, a, b, 0, scrolling == 2 ? kCGMomentumScrollPhaseContinue : kCGMomentumScrollPhaseBegin);
        scrolling = 2;
    }
    if (k == 'e') {
        if (scrolling == 1) Scroll(put, 0, 0, kCGScrollPhaseEnded, 0);
        if (scrolling == 2) Scroll(put, 0, 0, 0, kCGMomentumScrollPhaseEnd);
        scrolling = 0;
    }
    if (k == 'p') gClose = "e,0,0,0,0"; // il puntatore è già sull'iPad quando il gesto verrà riconosciuto
    if (k == 'w') ThreeFingers(a);
    if (strchr("curew", k)) {
        if (gWifi) LookSoon();
        active = NO;
        gClose = NULL;
        CGPoint there = put, back = home;
        void (^restore)(void) = ^{
            CGPoint now = Pointer(); // se intanto hai mosso il mouse, il puntatore resta dove l'hai portato
            if (active || hypot(now.x - there.x, now.y - there.y) >= 3) return;
            CGEventRef e = CGEventCreateMouseEvent(NULL, kCGEventMouseMoved, back, kCGMouseButtonLeft);
            CGEventPost(kCGHIDEventTap, e);
            CFRelease(e);
        };
        // dopo tre dita macOS guarda dov'è il puntatore per decidere quale schermo cambiare: gli si lascia il tempo
        if (k == 'w') dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), restore);
        else restore();
    }
}

// --- Collegamento con la pagina ---
@implementation Link
// Risposta di R(): dimensione visibile, aggiornamenti disegnati e gesti fatti sullo schermo.
- (BOOL)heard:(NSString *)value {
    if (![value isKindOfClass:NSString.class] ||
        sscanf(value.UTF8String, "%ux%ux%u", &_width, &_height, &_drawn) != 3) return NO; // caduta, o pagina ricaricata
    NSArray *parts = [value componentsSeparatedByString:@";"];
    if (parts.count > 1) [gScreen touched];
    for (NSUInteger i = 1; i < parts.count; i++) if (gScreen.running) Touch([parts[i] UTF8String], [gScreen origin]); // non quelli fatti prima del collegamento
    return YES;
}
- (BOOL)attach { return NO; }
- (BOOL)run:(NSString *)js { return NO; } // esegue js nella pagina, insieme alle immagini in blobs
- (BOOL)wait { return [self run:@""]; }   // aspetta che l'iPad si faccia vivo
- (BOOL)idle { return [self run:@""]; }   // niente da mandare: raccoglie i gesti
@end

// --- Web Inspector di Safari via USB ---
@interface Inspector : Link
@end
@implementation Inspector {
    void *_c;
    NSString *_me, *_sender, *_app;
    NSNumber *_page;
    NSMutableData *_partial;
    int _nextID;
    dispatch_semaphore_t _reply, _ended;
    NSDictionary *_answer;
    volatile BOOL _dead, _called; // _called: la pagina ha gesti da consegnare
    double _asked;
}
- (instancetype)initWithConnection:(void *)c {
    self = [super init];
    _c = c; _me = NSUUID.UUID.UUIDString; _sender = NSUUID.UUID.UUIDString; _partial = [NSMutableData data];
    _reply = dispatch_semaphore_create(0);
    return self;
}
- (BOOL)rpc:(NSString *)selector args:(NSDictionary *)args {
    NSMutableDictionary *a = [@{@"WIRConnectionIdentifierKey" : _me} mutableCopy];
    [a addEntriesFromDictionary:args];
    NSData *(^bin)(id) = ^(id o) {
        return [NSPropertyListSerialization dataWithPropertyList:o format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
    };
    NSData *body = bin(@{@"WIRFinalMessageKey" : bin(@{@"__selector" : selector, @"__argument" : a})});
    uint32_t n = htonl((uint32_t)body.length);
    NSMutableData *out = [NSMutableData dataWithBytes:&n length:4];
    [out appendData:body];
    for (size_t sent = 0; sent < out.length;) {
        int k = AMDServiceConnectionSend(_c, (const char *)out.bytes + sent, out.length - sent);
        if (k <= 0) return NO;
        sent += k;
    }
    return YES;
}
- (BOOL)read:(void *)buffer length:(size_t)n {
    for (size_t got = 0; got < n;) {
        int k = AMDServiceConnectionReceive(_c, (char *)buffer + got, n - got);
        if (k <= 0) return NO;
        got += k;
    }
    return YES;
}
// Prossimo messaggio completo {__selector, __argument}; nil = connessione caduta.
- (NSDictionary *)receive {
    for (;;) {
        uint32_t n;
        if (![self read:&n length:4] || (n = ntohl(n)) > 64 << 20) return nil;
        NSMutableData *d = [NSMutableData dataWithLength:n];
        if (![self read:d.mutableBytes length:n]) return nil;
        NSDictionary *m = [NSPropertyListSerialization propertyListWithData:d options:0 format:NULL error:nil];
        if (m[@"WIRPartialMessageKey"]) { [_partial appendData:m[@"WIRPartialMessageKey"]]; continue; }
        if (!m[@"WIRFinalMessageKey"]) return nil;
        [_partial appendData:m[@"WIRFinalMessageKey"]];
        NSDictionary *full = [NSPropertyListSerialization propertyListWithData:_partial options:0 format:NULL error:nil];
        _partial = [NSMutableData data];
        return full;
    }
}
// Aggancia l'icona «Mac» aperta sull'iPad. Le pagine di Safari non vengono toccate.
- (BOOL)attach {
    if (_page) return !_dead;
    if (![self rpc:@"_rpc_reportIdentifier:" args:@{}] || ![self rpc:@"_rpc_getConnectedApplications:" args:@{}]) return NO;
    Status(@"hand.tap.fill", NSColor.systemOrangeColor, L(@"Tocca «Mac» sull'iPad", @"Tap “Mac” on the iPad"),
        L(@"L'icona è nella schermata Home.", @"The icon is on the Home screen."), L(@"Aggiungi l'icona…", @"Add the Icon…"), @selector(addIcon:));
    NSDictionary *m;
    while (!_page && (m = [self receive])) {
        NSString *sel = m[@"__selector"];
        NSDictionary *a = m[@"__argument"];
        if ([sel isEqual:@"_rpc_reportConnectedApplicationList:"]) {
            for (NSString *app in a[@"WIRApplicationDictionaryKey"])
                [self rpc:@"_rpc_forwardGetListing:" args:@{@"WIRApplicationIdentifierKey" : app}];
        } else if ([sel isEqual:@"_rpc_applicationConnected:"]) {
            [self rpc:@"_rpc_forwardGetListing:" args:@{@"WIRApplicationIdentifierKey" : a[@"WIRApplicationIdentifierKey"]}];
        } else if ([sel isEqual:@"_rpc_applicationSentListing:"]) {
            for (NSDictionary *p in [a[@"WIRListingKey"] allValues]) {
                if (![p[@"WIRURLKey"] hasPrefix:@"data:"] || ![p[@"WIRTitleKey"] isEqual:@"iPad 2"]) continue;
                _page = p[@"WIRPageIdentifierKey"]; _app = a[@"WIRApplicationIdentifierKey"];
            }
        }
    }
    if (!_page || ![self rpc:@"_rpc_forwardSocketSetup:" args:[self target]]) return NO;
    _ended = dispatch_semaphore_create(0);
    [NSThread detachNewThreadWithBlock:^{ [self listen]; }];
    // gli avvisi della pagina arrivano come messaggi della console; quelli vecchi si buttano, o l'iPad li conserva e li rimanda
    return [self call:@"Console.enable" params:@{}] && [self call:@"Console.clearMessages" params:@{}];
}
// Legge tutto ciò che arriva: le risposte a call, e gli avvisi «c'è un gesto», che svegliano subito chi aspetta un fotogramma.
- (void)listen {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    for (;;) @autoreleasepool {
        NSDictionary *m = [self receive], *a = m[@"__argument"];
        NSString *sel = m[@"__selector"];
        BOOL ours = [a[@"WIRApplicationIdentifierKey"] isEqual:_app];
        if (!m || (ours && [sel isEqual:@"_rpc_applicationDisconnected:"]) ||
            (ours && [sel isEqual:@"_rpc_applicationSentListing:"] && !a[@"WIRListingKey"][_page.stringValue])) break; // pagina chiusa
        if (![sel isEqual:@"_rpc_applicationSentData:"]) continue;
        NSDictionary *r = [NSJSONSerialization JSONObjectWithData:a[@"WIRMessageDataKey"] options:0 error:nil];
        if (r[@"id"]) { _answer = r; dispatch_semaphore_signal(_reply); }
        else if ([r[@"method"] hasPrefix:@"Console."]) { _called = YES; [gScreen wake]; }
    }
    _dead = YES;
    dispatch_semaphore_signal(_reply);
    [gScreen wake];
    dispatch_semaphore_signal(_ended);
}
// Va chiamato prima di chiudere la connessione, che il lettore sta usando.
- (void)stop {
    if (!_ended) return;
    shutdown(AMDServiceConnectionGetSocket(_c), SHUT_RDWR);
    dispatch_semaphore_wait(_ended, DISPATCH_TIME_FOREVER);
}
- (NSDictionary *)call:(NSString *)method params:(NSDictionary *)params {
    int mine = ++_nextID;
    NSMutableDictionary *a = [[self target] mutableCopy];
    a[@"WIRSocketDataKey"] = [NSJSONSerialization dataWithJSONObject:@{@"id" : @(mine), @"method" : method, @"params" : params} options:0 error:nil];
    if (_dead || ![self rpc:@"_rpc_forwardSocketData:" args:a]) return nil;
    do {
        dispatch_semaphore_wait(_reply, DISPATCH_TIME_FOREVER);
        if (_dead) return nil;
    } while ([_answer[@"id"] intValue] != mine);
    return _answer;
}
- (NSDictionary *)target {
    return @{@"WIRApplicationIdentifierKey" : _app, @"WIRPageIdentifierKey" : _page, @"WIRSenderKey" : _sender};
}
// macOS manda 60 fotogrammi al secondo anche se non cambia nulla: un viaggio per ognuno terrebbe occupato l'iPad.
- (BOOL)idle { return _called || Now() - _asked > 0.25 ? [self run:@""] : !_dead; }
- (BOOL)run:(NSString *)js {
    _called = NO;
    _asked = Now();
    NSDictionary *r = [self call:@"Runtime.evaluate" params:@{@"expression" : [js stringByAppendingString:@";R()"], @"returnByValue" : @YES}];
    return [self heard:r[@"result"][@"result"][@"value"]];
}
@end

// --- Wi-Fi: la pagina apre un WebSocket verso il Mac ---
// Via Wi-Fi iOS 9 non lascia usare il Web Inspector. Il cavo però consegna alla pagina due chiavi casuali, nuove ogni volta
// e mai scritte su disco: solo chi le ha può collegarsi. Ogni messaggio è HMAC-SHA256 | IV | AES-256-CBC; la firma copre
// anche verso, sale della connessione e numero d'ordine, quindi non si può né alterare né ripetere un messaggio.
#define SEAL (CC_SHA256_DIGEST_LENGTH + kCCBlockSizeAES128)
@interface Peer : NSObject {
@public
    nw_connection_t c;
    uint8_t salt[32]; // metà a caso dal Mac e metà dall'iPad: nessuno dei due accetta la registrazione di un'altra volta
    BOOL met;         // la metà dell'iPad è arrivata
    uint64_t sent, got; // messaggi per verso: danno il numero d'ordine
}
@end
@implementation Peer
@end
@implementation Wireless {
    nw_listener_t _listener;
    dispatch_queue_t _queue; // tutto ciò che segue si tocca solo da qui
    dispatch_source_t _beat;
    uint8_t _aes[kCCKeySizeAES256], _mac[CC_SHA256_DIGEST_LENGTH];
    Peer *_peer, *_used; // collegato adesso; quello con cui Mirror ha cominciato
    int _waiting;        // connessioni che non hanno ancora mostrato le chiavi
    NSMutableArray<NSString *> *_in;
    dispatch_semaphore_t _any;
    uint64_t _done; // ultimo messaggio eseguito dalla pagina
    int _late;      // pezzi di suono arrivati tardi e buttati
    double _shipped[8]; // partenza delle ultime immagini
    unsigned _images;
    NSMutableData *_sound; // μ-law stereo in attesa di partire
    double _soundAt;       // quando va suonato il suo primo campione
    CFAbsoluteTime _heard, _said, _busy; // _busy: ultimo gesto o ultima immagine non minuscola
}
- (instancetype)init {
    self = [super init];
    _blobs = [NSMutableData data];
    _in = [NSMutableArray array];
    _sound = [NSMutableData data];
    _any = dispatch_semaphore_create(0);
    _queue = dispatch_queue_create("wireless", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INTERACTIVE, 0));
    arc4random_buf(_aes, sizeof _aes);
    arc4random_buf(_mac, sizeof _mac);
    nw_parameters_t how = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, ^(nw_protocol_options_t tcp) { nw_tcp_options_set_no_delay(tcp, true); });
    nw_protocol_options_t ws = nw_ws_create_options(nw_ws_version_13);
    nw_ws_options_set_maximum_message_size(ws, 1 << 16); // dall'iPad arrivano solo gesti
    nw_protocol_stack_prepend_application_protocol(nw_parameters_copy_default_protocol_stack(how), ws);
    _listener = nw_listener_create(how);
    if (!_listener) return nil;
    dispatch_semaphore_t open = dispatch_semaphore_create(0);
    __weak Wireless *weak = self;
    nw_listener_set_queue(_listener, _queue);
    nw_listener_set_state_changed_handler(_listener, ^(nw_listener_state_t state, nw_error_t e) { if (state > nw_listener_state_waiting) dispatch_semaphore_signal(open); });
    nw_listener_set_new_connection_handler(_listener, ^(nw_connection_t c) { [weak welcome:c]; });
    nw_listener_start(_listener);
    dispatch_semaphore_wait(open, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
    _beat = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_beat, DISPATCH_TIME_NOW, NSEC_PER_SEC / 20 * 3, NSEC_PER_SEC / 50);
    dispatch_source_set_event_handler(_beat, ^{ [weak beat]; });
    dispatch_resume(_beat);
    return self;
}
// JavaScript da dare alla pagina via cavo: dove collegarsi e con quali chiavi. nil se il Mac non è in rete.
- (NSString *)invitation {
    NSMutableArray *urls = [NSMutableArray array];
    struct ifaddrs *all = NULL;
    getifaddrs(&all);
    for (struct ifaddrs *i = all; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_RUNNING) || strncmp(i->ifa_name, "en", 2)) continue;
        [urls addObject:[NSString stringWithFormat:@"'ws://%s:%d'", inet_ntoa(((struct sockaddr_in *)i->ifa_addr)->sin_addr), nw_listener_get_port(_listener)]];
    }
    freeifaddrs(all);
    NSString *(^hex)(const uint8_t *) = ^(const uint8_t *k) {
        NSMutableString *h = [NSMutableString string];
        for (int i = 0; i < 32; i++) [h appendFormat:@"%02x", k[i]];
        return h;
    };
    return urls.count ? [NSString stringWithFormat:@"J([%@],'%@','%@')", [urls componentsJoinedByString:@","], hex(_aes), hex(_mac)] : nil;
}
- (void)welcome:(nw_connection_t)c {
    if (_waiting >= 8) { nw_connection_cancel(c); return; }
    Peer *p = [Peer new];
    p->c = c;
    arc4random_buf(p->salt, 16);
    _waiting++;
    __weak Wireless *weak = self;
    nw_connection_set_queue(c, _queue);
    nw_connection_set_state_changed_handler(c, ^(nw_connection_state_t state, nw_error_t e) {
        if (state == nw_connection_state_ready) [weak push:[NSData dataWithBytes:p->salt length:16] to:p];
        else if (state == nw_connection_state_failed) nw_connection_cancel(p->c);
        else if (state == nw_connection_state_cancelled) [weak lost:p];
    });
    nw_connection_start(c);
    [self listen:p];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), _queue, ^{ if (!p->got) nw_connection_cancel(p->c); });
}
- (void)lost:(Peer *)p {
    if (!p->got) _waiting--;
    nw_connection_set_state_changed_handler(p->c, NULL); // altrimenti si tengono in vita a vicenda
    if (p != _peer) return;
    _peer = nil;
    dispatch_semaphore_signal(_any);
    [gScreen wake];
}
- (void)listen:(Peer *)p {
    __weak Wireless *weak = self;
    nw_connection_receive_message(p->c, ^(dispatch_data_t data, nw_content_context_t context, bool complete, nw_error_t error) {
        if (error || !data || ![weak take:(NSData *)data from:p]) nw_connection_cancel(p->c);
        else [weak listen:p];
    });
}
// verso ('m' dal Mac, 'i' dall'iPad) | sale | numero d'ordine | corpo
- (void)sign:(const uint8_t *)body length:(size_t)n way:(uint8_t)way order:(uint64_t)order peer:(Peer *)p into:(uint8_t *)out {
    CCHmacContext h;
    CCHmacInit(&h, kCCHmacAlgSHA256, _mac, sizeof _mac);
    CCHmacUpdate(&h, &way, 1);
    CCHmacUpdate(&h, p->salt, sizeof p->salt);
    CCHmacUpdate(&h, &order, 8);
    CCHmacUpdate(&h, body, n);
    CCHmacFinal(&h, out);
}
- (BOOL)take:(NSData *)d from:(Peer *)p {
    if (!p->met) {
        if (d.length != 16) return NO;
        memcpy(p->salt + 16, d.bytes, 16);
        return p->met = YES;
    }
    if (d.length < SEAL + kCCBlockSizeAES128) return NO;
    const uint8_t *b = d.bytes, *body = b + CC_SHA256_DIGEST_LENGTH;
    uint8_t seal[CC_SHA256_DIGEST_LENGTH];
    [self sign:body length:d.length - CC_SHA256_DIGEST_LENGTH way:'i' order:p->got peer:p into:seal];
    if (timingsafe_bcmp(seal, b, sizeof seal)) return NO;
    NSMutableData *text = [NSMutableData dataWithLength:d.length];
    size_t n = 0;
    if (CCCrypt(kCCDecrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, _aes, sizeof _aes, body, b + SEAL, d.length - SEAL, text.mutableBytes, text.length, &n)) return NO;
    text.length = n;
    if (!p->got++) { // ha le chiavi: prende il posto della connessione di prima
        _waiting--;
        if (_peer) nw_connection_cancel(_peer->c);
        _peer = p;
        [_in removeAllObjects];
    }
    if (p != _peer) return NO;
    _heard = CFAbsoluteTimeGetCurrent();
    NSString *s = [[NSString alloc] initWithData:text encoding:NSASCIIStringEncoding]; // messaggi eseguiti , suoni in ritardo | R()
    if (!s) return NO;
    [_in addObject:s];
    dispatch_semaphore_signal(_any);
    if ([s containsString:@";"]) { _busy = _heard; [gScreen wake]; } // c'è un gesto: subito
    return YES;
}
- (void)push:(NSData *)d to:(Peer *)p {
    nw_content_context_t context = nw_content_context_create("m");
    nw_content_context_set_metadata_for_protocol(context, nw_ws_create_metadata(nw_ws_opcode_binary));
    nw_connection_send(p->c, dispatch_data_create(d.bytes, d.length, NULL, DISPATCH_DATA_DESTRUCTOR_DEFAULT), context, true, ^(nw_error_t e) {});
}
// lunghezza del JavaScript | JavaScript | immagini
- (void)say:(NSString *)js blobs:(NSData *)blobs to:(Peer *)p {
    NSData *code = [js dataUsingEncoding:NSUTF8StringEncoding];
    uint32_t length = (uint32_t)code.length;
    NSMutableData *plain = [NSMutableData dataWithBytes:&length length:4];
    [plain appendData:code];
    if (blobs) [plain appendData:blobs];
    NSMutableData *out = [NSMutableData dataWithLength:SEAL + plain.length + kCCBlockSizeAES128];
    uint8_t *b = out.mutableBytes, *body = b + CC_SHA256_DIGEST_LENGTH;
    arc4random_buf(body, kCCBlockSizeAES128);
    size_t n = 0;
    CCCrypt(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, _aes, sizeof _aes, body, plain.bytes, plain.length, b + SEAL, out.length - SEAL, &n);
    out.length = SEAL + n;
    [self sign:body length:out.length - CC_SHA256_DIGEST_LENGTH way:'m' order:p->sent++ peer:p into:b];
    [self push:out to:p];
    _said = CFAbsoluteTimeGetCurrent();
}
// Un messaggio al secondo anche a riposo: se per 5 secondi non risponde, l'iPad non c'è più. Mentre lo usi 6 al secondo:
// dopo un quarto di secondo di silenzio la radio dell'iPad si assopisce, e l'immagine dopo tarderebbe di 100 ms.
- (void)beat {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_peer && now - _heard > 5) nw_connection_cancel(_peer->c);
    else if (_peer && now - _said > (now - _busy < 5 ? 0.13 : 0.9)) [self say:@"" blobs:nil to:_peer];
}
- (BOOL)ready {
    __block BOOL yes;
    dispatch_sync(_queue, ^{ yes = self->_peer != nil; });
    return yes;
}
- (BOOL)attach {
    dispatch_sync(_queue, ^{ self->_used = self->_peer; [self->_in removeAllObjects]; });
    _done = _images = _late = 0;
    _lead = 0.05;
    _sounding = NO;
    return _used != nil;
}
- (BOOL)hear:(double)seconds {
    dispatch_semaphore_wait(_any, dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC));
    while (!dispatch_semaphore_wait(_any, DISPATCH_TIME_NOW)) {} // si leggono tutti insieme
    __block NSArray *all;
    __block BOOL same;
    dispatch_sync(_queue, ^{ all = [self->_in copy]; [self->_in removeAllObjects]; same = self->_peer && self->_peer == self->_used; });
    for (NSString *s in all) {
        NSRange bar = [s rangeOfString:@"|"];
        if (bar.location == NSNotFound) return NO;
        char *more; // messaggi eseguiti , suoni in ritardo
        _done = strtoull(s.UTF8String, &more, 10);
        int late = atoi(more + (*more == ','));
        if (late > _late) gLater = MIN(gLater + 0.1, 0.8);
        _late = late;
        _sounding = [s characterAtIndex:MAX(bar.location, 1) - 1] == 's';
        unsigned before = _drawn;
        if (bar.location + 1 < s.length && ![self heard:[s substringFromIndex:bar.location + 1]]) return NO;
        for (unsigned i = before; i < _drawn && _drawn <= _images; i++) _lead += (Now() - _shipped[i % 8] - _lead) / 10;
    }
    return same;
}
// Le immagini non aspettano risposta: a frenare ci pensa chi conta quante ne ha disegnate. Tutto il resto sì.
- (BOOL)run:(NSString *)js {
    __block uint64_t mine = 0;
    size_t weight = _blobs.length;
    BOOL image = weight > 0;
    if (js.length) dispatch_sync(_queue, ^{
        if (!self->_peer || self->_peer != self->_used) return;
        [self say:js blobs:self->_blobs to:self->_peer];
        if (weight > 1 << 13) self->_busy = self->_said; // un orologio che cambia non conta
        mine = self->_peer->sent;
    });
    _blobs.length = 0;
    if (js.length && !mine) return NO;
    if (image) _shipped[_images++ % 8] = Now();
    if (!js.length || image) return [self hear:0];
    for (CFAbsoluteTime t = CFAbsoluteTimeGetCurrent(); _done < mine && CFAbsoluteTimeGetCurrent() - t < 5;) if (![self hear:0.1]) return NO;
    return _done >= mine;
}
- (BOOL)wait { return [self hear:0.25]; }

// Il suono parte da solo, a pezzi di 1920 campioni (44 ms). μ-law: metà dei dati, e all'iPad basta una tabella.
#define PIECE 1920
static uint8_t MuLaw(int v) {
    int sign = v < 0 ? 0x80 : 0, e = 7;
    v = MIN(abs(v), 32635) + 132;
    for (int m = 0x4000; e && !(v & m); m >>= 1) e--;
    return ~(sign | e << 4 | (v >> (e + 3) & 15));
}
- (void)play:(const int16_t *)pcm frames:(unsigned)n at:(double)at {
    NSMutableData *d = [NSMutableData dataWithLength:n * 2];
    for (unsigned i = 0; i < n * 2; i++) ((uint8_t *)d.mutableBytes)[i] = MuLaw(pcm[i] * gGain);
    dispatch_async(_queue, ^{
        double next = self->_soundAt + self->_sound.length / 88200.;
        if (self->_sound.length && fabs(next - at) > 0.005) [self ship]; // macOS non manda i silenzi: qui c'è un buco
        if (!self->_sound.length) {
            self->_soundAt = at;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), self->_queue, ^{ if (self->_soundAt == at) [self ship]; }); // la coda di un suono finito
        }
        [self->_sound appendData:d];
        if (self->_sound.length >= PIECE * 2) [self ship];
    });
}
- (void)ship {
    while (_sound.length) {
        NSMutableData *piece = [[_sound subdataWithRange:NSMakeRange(0, MIN(_sound.length, PIECE * 2))] mutableCopy];
        NSUInteger had = piece.length;
        piece.length = PIECE * 2;
        memset(piece.mutableBytes + had, 0xff, PIECE * 2 - had); // silenzio
        double zero = floor(_soundAt / 1000) * 1000;             // numeri corti, nella pagina contano solo le differenze
        if (_peer && _peer == _used) [self say:[NSString stringWithFormat:@"A(%.4f,%.4f)", Now() - zero, _soundAt - zero] blobs:piece to:_peer];
        [_sound replaceBytesInRange:NSMakeRange(0, had) withBytes:NULL length:0];
        _soundAt += had / 88200.;
        if (_sound.length < PIECE * 2) break;
    }
}
- (void)close {
    dispatch_source_cancel(_beat);
    nw_listener_cancel(_listener);
    dispatch_sync(_queue, ^{ if (self->_peer) nw_connection_cancel(self->_peer->c); });
}
@end

static NSString *const kPage =
    @"var old=window.C&&C.canvas;document.body.innerHTML='<canvas></canvas><canvas></canvas>';document.body.style.cssText='margin:0;background:#000;overflow:hidden';"
     "var cs=document.getElementsByTagName('canvas');for(var k=0;k<2;k++)cs[k].style.cssText='position:absolute;left:0;top:0;-webkit-transform:translateZ(0);z-index:'+(1-k);"
     "window.C=cs[0].getContext('2d');window.Y=cs[1].getContext('2d');"
     // Girando l'iPad, iOS 9 può lasciare la pagina ingrandita: innerWidth e innerHeight allora mentono, queste due no. flat()
     // toglie l'ingrandimento; il testo deve cambiare ogni volta, o iOS non lo rilegge.
     "function vw(){return document.documentElement.clientWidth}function vh(){return document.documentElement.clientHeight}"
     "var flip=0,flatAt=0;function flat(now){if(!now&&(innerWidth==vw()||Date.now()-flatAt<500))return;flatAt=Date.now();var m=document.querySelector('meta[name=viewport]');"
     "if(m)m.content='width=device-width,initial-scale=1,minimum-scale=1,maximum-scale=1,user-scalable=no'+((flip^=1)?',shrink-to-fit=no':'')}flat(1);"
     // Se l'iPad è stato girato, l'ultima immagine resta in vista, adattata, finché non arriva la prima nella forma nuova.
     "window.size=function(){var w=cs[0].width=cs[1].width=vw(),h=cs[0].height=cs[1].height=vh();"
     "if(old){var q=Math.min(w/old.width,h/old.height),a=old.width*q,b=old.height*q;C.drawImage(old,(w-a)/2,(h-b)/2,a,b);old=0}};"
     // Via Wi-Fi, sul bordo destro: indietro (solo se l'app ha dove tornare), schermata iniziale e tastiera. iOS apre la
     // tastiera solo da un tocco diretto, quindi il pulsante sta qui. K tiene sempre "xx": da come cambia si capisce cosa hai
     // scritto o cancellato. r = tasti che la tastiera dell'iPad non ha, appena sopra. M = cerchio sotto il dito: lo disegna
     // l'iPad da solo, così il tocco si vede subito anche se il Wi-Fi è lento. low = altezza libera con la tastiera aperta.
     "var M=0;function mark(x,y,s){M.style.webkitTransition='none';M.style.webkitTransform='translate3d('+x+'px,'+y+'px,0) scale('+s+')';M.style.opacity=1}"
     "function fade(){if(M){M.style.webkitTransition='opacity .25s';M.style.opacity=0}}"
     "function bar(){var b=document.createElement('div'),r=document.createElement('div'),on=0,top=vh()/2-54,y=0,moved=0,low=0;M=document.createElement('div');"
     "M.style.cssText='position:absolute;left:-28px;top:-28px;width:56px;height:56px;box-sizing:border-box;border-radius:28px;background:rgba(130,130,140,.4);border:1px solid rgba(255,255,255,.7);opacity:0;z-index:7';"
     "b.style.cssText='position:absolute;right:0;width:48px;background:rgba(35,35,40,.6);border-radius:14px 0 0 14px;z-index:9;-webkit-transform:translateZ(0)';"
     "b.innerHTML='<svg style=display:none width=48 height=54 fill=none stroke=#fff stroke-width=2><path d=M28,16L17,27L28,38 /></svg><svg width=48 height=54 fill=none stroke=#fff stroke-width=2><path d=M13,28L24,18L35,28M16,26V38H32V26 /></svg><svg width=48 height=54 fill=none stroke=#fff stroke-width=2><path d=M11,17H37V35H11ZM15,22H17M20,22H22M25,22H27M30,22H33M15,26H17M20,26H22M25,26H27M30,26H33M18,31H30 /></svg>';"
     "function place(){var h=on?162:108;b.style.height=h+'px';b.style.top=Math.max(0,Math.min((low||vh())-h,top+108-h))+'px'}place();"
     "W.back=function(v){on=v;b.firstChild.style.display=v?'inline':'none';place()};"
     "var it=/^it/.test(navigator.language);r.style.cssText='position:absolute;left:0;width:100%;height:40px;display:none;background:rgba(35,35,40,.95);color:#fff;font:17px/40px -apple-system,sans-serif;text-align:center;z-index:8;-webkit-transform:translateZ(0)';"
     "r.innerHTML=['Esc','Tab','\\u2190','\\u2193','\\u2191','\\u2192',it?'Copia':'Copy',it?'Incolla':'Paste',it?'Annulla':'Undo'].map(function(x){return'<div style=float:left;width:11.11%;border-radius:8px>'+x+'</div>'}).join('');"
     "r.ontouchstart=function(e){e.preventDefault();e.stopPropagation();var k=Math.min(8,Math.floor(e.changedTouches[0].pageX/vw()*9));r.children[k].style.background='#667';add('q',k,0)};"
     "r.ontouchmove=function(e){e.preventDefault();e.stopPropagation()};r.ontouchend=r.ontouchcancel=function(e){e.preventDefault();e.stopPropagation();for(var k=0;k<9;k++)r.children[k].style.background=''};"
     "K=document.createElement('textarea');K.value='xx';K.setAttribute('autocapitalize','off');K.setAttribute('autocorrect','off');K.setAttribute('spellcheck','false');"
     "K.style.cssText='position:absolute;left:0;top:0;width:1px;height:1px;padding:0;border:0;opacity:0;font-size:16px';[K,M,r,b].forEach(function(x){document.body.appendChild(x)});"
     "b.ontouchstart=function(e){e.preventDefault();e.stopPropagation();y=e.touches[0].pageY;moved=0};"
     "b.ontouchmove=function(e){e.preventDefault();e.stopPropagation();var d=e.touches[0].pageY-y;if(!moved&&Math.abs(d)<12)return;moved=1;y+=d;top=Math.max(0,Math.min(vh()-108,top+d));place()};"
     "b.ontouchend=function(e){e.preventDefault();e.stopPropagation();sound();if(moved)return;var k=Math.floor((y-parseFloat(b.style.top))/54)+(on?0:1);if(!k)add('b',0,0);else if(k==1)add('h',0,0);else if(W.kb)K.blur();else K.focus()};"
     "K.oninput=function(){var v=K.value,n=0;while(n<2&&v[n]=='x')n++;for(var j=n;j<2;j++)add('t',8,0);for(j=n;j<v.length;j++){var c=v.charCodeAt(j);"
     "if(c>=55296&&c<56320)c=(c-55296)*1024+v.charCodeAt(++j)-56320+65536;add('t',c==10?13:c,0)}K.value='xx';K.setSelectionRange(2,2)};"
     // innerHeight dice quanto resta libero; se non lo dice, valgono le altezze della tastiera di iOS 9
     "function room(){return innerHeight>150&&innerHeight<vh()-100?innerHeight:C.canvas.height-(C.canvas.width<C.canvas.height?313:407)}"
     "function open(){var h=room()-40;if(!W.kb||h==low)return;scrollTo(0,0);low=h;r.style.top=h+'px';r.style.display='block';place();add('k',h,innerHeight)}"
     "K.onfocus=function(){W.kb=1;K.setSelectionRange(2,2);setTimeout(open,350);setTimeout(open,900)};"
     "K.onblur=function(){W.kb=low=0;r.style.display='none';place();scrollTo(0,0);add('k',0,0)};window.onorientationchange=function(){K.blur()}}"
     "function sound(){if(W.snd&&!window.X){X=new webkitAudioContext;var q=X.createBufferSource();q.buffer=X.createBuffer(1,1,44100);q.connect(X.destination);q.start(0)}}"
     "if(window.W){W.kb=W.late=0;if(W.use)bar()}"
     // E = gesti da consegnare al Mac [tipo,x,y,a,b]: c clic, r destro, d/m/u trascina, s scorri di a,b, i inerzia, e fine
     // scorrimento, p terzo dito appoggiato, w tre dita (a: 1 sinistra, 2 destra, 3 su, 4 giù), una volta per gesto.
     // Via Wi-Fi (M) un dito scorre, come su ogni iPad. Dopo mezzo secondo fermo il cerchio cresce: da lì spostarlo trascina,
     // alzarlo è il clic destro. Toccare mentre scorre ancora per inerzia la ferma e basta.
     // Il primo gesto in coda sveglia il Mac con un messaggio della console: nessuno deve chiedere di continuo.
     "window.E=[];var t=null,roll=0;"
     "function tell(){if(window.W&&W.use){if(W.on)W.say()}else console.log('gesto')}"
     "function add(k,x,y,a,b){if(!E.length)tell();var l=E[E.length-1];a=a||0;b=b||0;if(l&&l[0]==k){if(k=='m')E.pop();if(k=='s'||k=='i'){E.pop();a+=l[3];b+=l[4]}}E.push([k,x,y,a,b])}"
     "function mid(e){var x=0,y=0,n=e.touches.length;for(var k=0;k<n;k++){x+=e.touches[k].pageX/n;y+=e.touches[k].pageY/n}return{x:x,y:y}}"
     "function stop(){if(roll){clearInterval(roll);roll=0;add('e',0,0)}}"
     "function speed(){var l=t.v[t.v.length-1],f=t.v[0],q=l.t-f.t;return q>0&&Date.now()-l.t<60?{x:(l.x-f.x)/q,y:(l.y-f.y)/q}:{x:0,y:0}}"
     "document.ontouchstart=function(e){e.preventDefault();var p=mid(e),n=e.touches.length,q=M&&roll;stop();"
     "if(n==1){t={x:p.x,y:p.y,v:[],s:Date.now(),q:q,h:setTimeout(function(){if(!t||t.g)return;if(M){t.k=1;mark(t.x,t.y,1.6)}else{add('r',t.x,t.y);t=null}},M?500:600)};if(M)mark(p.x,p.y,1);return}fade();"
     // spesso due o tre dita arrivano nello stesso istante: allora non c'è nessun gesto a un dito da chiudere
     "if(t){clearTimeout(t.h);if(t.g=='m')add('u',t.x,t.y);if((t.g=='s'&&t.on)||(t.g=='w'&&!t.on))add('e',0,0)}"
     "t={x:p.x,y:p.y,X:p.x,Y:p.y,v:[],s:Date.now(),g:n==2?'s':n==3?'w':'-'};if(n==3)add('p',p.x,p.y)};"
     "function swipe(min){var a=t.x-t.X,b=t.y-t.Y;if(a*a+b*b<min*min)return;t.on=1;add('w',t.X,t.Y,Math.abs(a)>Math.abs(b)?(a<0?1:2):(b<0?3:4))}"
     "document.ontouchmove=function(e){e.preventDefault();if(!t)return;var p=mid(e),a=p.x-t.x,b=p.y-t.y;"
     "t.v.push({t:Date.now(),x:p.x,y:p.y});while(t.v.length>2&&t.v[t.v.length-1].t-t.v[0].t>100)t.v.shift();"
     "if(!t.g){if(a*a+b*b<100||Date.now()-t.s<60)return;clearTimeout(t.h);if(M&&!t.k){t.g='s';t.on=1;fade()}else{t.g='m';add('d',t.x,t.y)}}"
     "if(t.g=='m'){add('m',p.x,p.y);if(M)mark(p.x,p.y,1.6)}"
     "if(t.g=='s'){if(!t.on&&(a*a+b*b<16||Date.now()-t.s<40))return;t.on=1;add('s',p.x,p.y,a,b)}"
     "t.x=p.x;t.y=p.y;if(t.g=='w'&&!t.on)swipe(35)};"
     "document.ontouchend=document.ontouchcancel=function(e){if(window.W)sound();fade();if(!t)return;clearTimeout(t.h);var g=t.g,x=t.x,y=t.y,v=t.v.length?speed():{x:0,y:0};"
     "if(!g){if(t.k)add('r',x,y);else if(!t.q)add('c',x,y)}if(g=='m')add('u',x,y);"
     "if(g=='w'){if(!t.on)swipe(12);if(!t.on)add('e',0,0)}" // un colpetto corto, o un dito alzato prima degli altri
     "if(g=='s'&&t.on){if(Math.abs(v.x)+Math.abs(v.y)<.15)add('e',0,0);else roll=setInterval(function(){add('i',x,y,v.x*16,v.y*16);v.x*=.955;v.y*=.955;"
     "if(Math.abs(v.x)+Math.abs(v.y)<.03)stop()},16)}t=null};"
     "window.R=function(){flat();var c=window.W&&W.kb&&C.canvas;return(c?c.width+'x'+c.height:vw()+'x'+vh())+'x'+D+E.splice(0).map(function(e){return';'+e[0]+','+e.slice(1).map(function(n){return n.toFixed(3)})}).join('')};"
     // U(spostamento, x, y, jpeg, ...): un aggiornamento. Si disegna tutto insieme quando le sue immagini sono pronte, in
     // ordine (Q). D = aggiornamenti disegnati. L'iPad ha 512 MB: le immagini si riusano (P) e passano da Blob revocati,
     // perché con gli URL data: la memoria finisce in due minuti. Uno spostamento si compone sul canvas nascosto Y, che poi
     // passa davanti: farlo sul canvas visibile dimezza la velocità.
     "window.D=0;window.Q=[];window.P=[];"
     "function go(){while(Q.length&&!Q[0].n){var u=Q.shift(),m=u.m,c=C.canvas;"
     "if(m[4]){var h=m[3]-Math.abs(m[4]),to=m[1]+Math.max(0,-m[4]),fr=m[1]+Math.max(0,m[4]);"
     "if(m[2]<c.width||m[3]<c.height)Y.drawImage(c,0,0);Y.drawImage(c,m[0],fr,m[2],h,m[0],to,m[2],h);"
     "Y.canvas.style.zIndex=1;c.style.zIndex=0;var f=C;C=Y;Y=f}"
     "u.i.forEach(function(i){if(i.naturalWidth)C.drawImage(i,i.x0,i.y0);URL.revokeObjectURL(i.src);P.push(i)});D++;if(window.W&&W.use&&W.on)W.say()}}"
     "window.U=function(m){var u={m:m,i:[],n:(arguments.length-1)/3};Q.push(u);for(var k=1;k<arguments.length;k+=3){"
     "var i=P.pop()||new Image,b=arguments[k+2],a;if(b.length==2&&typeof b!='string')a=B.subarray(b[0],b[0]+b[1]);" // via Wi-Fi: posto in B
     "else{b=atob(b);var n=b.length;a=new Uint8Array(n);while(n--)a[n]=b.charCodeAt(n)}"
     "i.x0=arguments[k];i.y0=arguments[k+1];u.i.push(i);i.onload=i.onerror=function(){u.n--;go()};"
     "i.src=URL.createObjectURL(new Blob([a],{type:'image/jpeg'}))}go()};"
     // A(adesso, quando): suona B all'istante giusto. Le due ore sono del Mac; o è la differenza con l'orologio audio
     // dell'iPad, presa dal messaggio arrivato più in fretta negli ultimi 5-10 s. I pezzi si attaccano senza buchi e la
     // velocità corregge di pochi millesimi la deriva fra i due orologi. Un pezzo arrivato tardi si butta: mai fuori tempo.
     "var L=[];for(var k=0;k<256;k++){var u=~k&255,v=(((u&15)<<3)+132<<(u>>4&7))-132;L[k]=(u&128?-v:v)/32768}"
     "window.A=function(now,at){if(!window.X||!X.currentTime)return;var c=X.currentTime,o=c-now,n=B.length/2;"
     "if(!(c-A.t<5&&c>=A.t)){A.p=c-A.t<10&&c>=A.t?A.q:o;A.q=o;A.t=c}A.q=Math.min(A.q,o);"
     "at+=Math.min(A.p,A.q);var e=A.n-at,g=1;if(!(Math.abs(e)<.06)){A.n=at;e=0}if(A.n<c+.005){if(window.W)W.late=(W.late||0)+1;A.n=0;return}"
     "if(Math.abs(e)>.004)g=1+Math.max(-.004,Math.min(.004,e/10));"
     "var s=X.createBufferSource(),b=(A.b=A.b||[]).length<30?X.createBuffer(2,n,44100):A.b.shift(),l=b.getChannelData(0),r=b.getChannelData(1);A.b.push(b);"
     "for(var k=0;k<n;k++){l[k]=L[B[2*k]];r[k]=L[B[2*k+1]]}s.buffer=b;s.playbackRate.value=g;s.connect(X.destination);s.start(A.n);A.n+=n/44100/g};"
     // J(indirizzi, chiavi): si collega al Mac via Wi-Fi e si ricollega da sola. Vedi Wireless. W.use = il Mac disegna da qui.
     "window.J=function(urls,ke,km){if(window.W)W.quit();"
     "var S=crypto.webkitSubtle,H={name:'HMAC',hash:{name:'SHA-256'}},w=window.W={on:0,use:0},s=null,tries=0,end=0,last=0;"
     "function bytes(h){return new Uint8Array(h.match(/../g).map(function(x){return parseInt(x,16)}))}"
     "w.say=function(){};w.quit=function(){end=1;w.on=w.use=0;clearInterval(w.t);if(s)s.close()};"
     "function open(k){if(end)return;var c=s=new WebSocket(urls[tries++%urls.length]),mine=crypto.getRandomValues(new Uint8Array(16)),salt=null,got=0,put=0,said=0,i=Promise.resolve(),o=i;"
     "c.binaryType='arraybuffer';last=Date.now();c.onopen=function(){c.send(mine)};"
     "function tag(way,n,b){var a=new Uint8Array(41+b.length);a[0]=way;a.set(salt,1);new DataView(a.buffer).setUint32(33,n,true);a.set(b,41);return a}"
     "c.onclose=function(){if(s==c){s=null;w.on=0;setTimeout(function(){if(!s)open(k)},tries<60?700:5000)}};"
     "w.drop=function(){c.onclose();c.close()};"
     "w.say=function(){if(said)return;said=1;o=o.then(function(){said=0;var v=crypto.getRandomValues(new Uint8Array(16)),t=got+','+(w.late||0)+(window.X&&X.currentTime?'s|':'|')+(w.use?R():''),b=new Uint8Array(t.length);"
     "for(var j=0;j<t.length;j++)b[j]=t.charCodeAt(j);return S.encrypt({name:'AES-CBC',iv:v},k[0],b).then(function(x){b=new Uint8Array(16+x.byteLength);b.set(v);b.set(new Uint8Array(x),16);"
     "return S.sign(H,k[1],tag(105,put++,b))}).then(function(x){var a=new Uint8Array(32+b.length);a.set(new Uint8Array(x));a.set(b,32);if(c.readyState==1)c.send(a)})})['catch'](function(){c.close()})};"
     "c.onmessage=function(m){var d=new Uint8Array(m.data),b=d.subarray(32);last=Date.now();if(!salt){salt=new Uint8Array(32);salt.set(d);salt.set(mine,16);w.on=1;tries=0;w.say();return}"
     "i=i.then(function(){return S.verify(H,k[1],d.subarray(0,32),tag(109,got,b))}).then(function(ok){if(!ok)throw 0;return S.decrypt({name:'AES-CBC',iv:b.subarray(0,16)},k[0],b.subarray(16))})"
     ".then(function(p){p=new Uint8Array(p);var n=new DataView(p.buffer).getUint32(0,true),t='';for(var j=4;j<4+n;j+=8192)t+=String.fromCharCode.apply(null,p.subarray(j,Math.min(j+8192,4+n)));"
     "window.B=p.subarray(4+n);if(n)try{(0,eval)(decodeURIComponent(escape(t)))}catch(e){}got++;w.say()})['catch'](function(){c.close()})}}"
     "Promise.all([S.importKey('raw',bytes(ke),{name:'AES-CBC'},false,['encrypt','decrypt']),S.importKey('raw',bytes(km),H,false,['sign','verify'])]).then(function(k){open(k);"
     "w.t=setInterval(function(){if(s&&Date.now()-last>5000)w.drop()},1000)})}";

static NSString *const kBlank = @"C.fillRect(0,0,9999,9999)";

static AMDevice volatile gDevice;
static void *StartService(AMDevice d, CFStringRef name) {
    void *c = NULL;
    if (AMDeviceStartSession(d)) return NULL;
    int e = AMDeviceSecureStartService(d, name, NULL, &c);
    AMDeviceStopSession(d);
    return e ? NULL : c;
}
// Una richiesta sola a un servizio dell'iPad. NO se il servizio non parte.
static BOOL Ask(AMDevice d, CFStringRef service, NSDictionary *request) {
    void *c = StartService(d, service);
    if (!c) return NO;
    NSData *p = [NSPropertyListSerialization dataWithPropertyList:request format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
    uint32_t n = htonl((uint32_t)p.length);
    AMDServiceConnectionSend(c, &n, 4);
    AMDServiceConnectionSend(c, p.bytes, p.length);
    AMDServiceConnectionReceive(c, &n, 4); // attende la conferma prima di chiudere
    AMDServiceConnectionInvalidate(c);
    return YES;
}

static CFAbsoluteTime gSeen;  // ultima volta che l'iPad ha risposto

static BOOL Locked(void) {
    NSDictionary *session = CFBridgingRelease(CGSessionCopyCurrentDictionary());
    return CGDisplayIsAsleep(CGMainDisplayID()) || [session[@"CGSSessionScreenIsLocked"] boolValue];
}
// SÌ se l'iPad è stato girato: va richiamato con lo stesso collegamento.
static BOOL Mirror(AMDevice device, Link *web) {
    static BOOL greeted; // schermata iniziale già mostrata per questo passaggio al Wi-Fi
    BOOL over = web == gNet;
    if (![web attach]) {
        if (!over) Status(@"gearshape.fill", NSColor.systemOrangeColor, L(@"Attiva Ispettore web", @"Turn on Web Inspector"),
            L(@"Sull'iPad: Impostazioni › Safari › Avanzate.", @"On the iPad: Settings › Safari › Advanced."), nil, NULL);
        return NO;
    }
    if (![web run:[NSString stringWithFormat:@"if(window.W)W.use=%d;%@", over, kPage]]) return NO;
    if (!over) sleep(1); // Safari assesta la dimensione visibile dopo aver letto il viewport
    if (![web run:@"size()"] || !web.width) return NO;
    unsigned w = web.width, h = web.height;
    if (gScreen && ![gScreen fits:w height:h]) { HideHome(); [gScreen turnTo:w height:h]; }
    if (!gScreen) {
        gScreen = [[Screen alloc] initWithWidth:w height:h];
        if (!gScreen) {
            Status(@"exclamationmark.triangle.fill", NSColor.systemRedColor, L(@"Lo schermo non parte", @"The display won't start"),
                L(@"Chiudi e riapri l'app.", @"Quit and reopen the app."), nil, NULL);
            return NO;
        }
        sleep(1); // il tempo di comparire nell'elenco di macOS
    }
    [gScreen redrawAll];
    if (!over) UseSpeaker(NO);
    else dispatch_async(Desk(), ^{ // dopo una rotazione o una caduta: di nuovo a misura
        gVisible = 0;
        for (int i = 0; i < 400 && !gScreen.running; i++) usleep(50000);
        for (int i = 0; i < 4; i++, usleep(400000)) { // finché macOS sistema lo schermo nuovo può spostare ancora le finestre
            dispatch_async(dispatch_get_main_queue(), ^{ if (gHome.visible && !NSEqualRects(gHome.frame, [gScreen screen].frame)) ShowHome(); });
            Fill(0);
        }
    });
    unsigned sent = 0, updates = 0; size_t bytes = 0;
    int tries = over ? 10 : 3; // tentativi di collegamento: di più se sei in un'altra stanza; 0 se l'hai scollegato tu, per non insistere
    BOOL up = YES, was = NO;
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent(), ipad = 0, invited = 0, turned = 0;
    NSString *trouble = nil;
    BOOL again = NO, back = NO; // back: il pulsante «indietro» si vede
    // esce se il cavo si stacca, la pagina si chiude o l'iPad viene girato: il chiamante riprova da capo
    while (up && !gQuit && !(over && !gWifi)) @autoreleasepool {
        gSeen = CFAbsoluteTimeGetCurrent();
        if (web.width == w && web.height == h) turned = 0;
        else if (!turned) turned = gSeen;
        else if ((again = gSeen - turned > 0.4)) break; // il tempo di finire l'animazione di iOS
        // il cavo dà alla pagina le chiavi per il Wi-Fi e continua a disegnare finché il Wi-Fi non è pronto
        if (!over && (gWifi || gAuto)) {
            if (!gNet) gNet = [Wireless new];
            if (gNet.ready) { if (gWifi) break; }
            else if (!invited) {
                NSString *js = [gNet invitation];
                if (js) up = [web run:js];
                invited = gSeen;
            } else if (gWifi && gSeen - invited > 12) {
                UseWifi(NO);
                invited = 0;
                trouble = L(@"L'iPad non risponde via Wi-Fi: è sulla stessa rete del Mac?", @"The iPad isn't answering over Wi-Fi. Is it on the same network as the Mac?");
            }
        } else if (!over && gNet) { [gNet close]; gNet = nil; invited = 0; }
        if (gWifi) trouble = nil;
        if (!gScreen.running) {
            if (was) { was = NO; HideHome(); up = [web run:kBlank]; tries = 0; } // niente immagine congelata
            if (Locked()) {
                Status(@"moon.fill", NSColor.secondaryLabelColor, L(@"In pausa", @"Paused"),
                    L(@"Riprende da solo quando sblocchi il Mac.", @"It resumes when you unlock the Mac."), nil, NULL);
                tries = 3;
            }
            else if (!AXIsProcessTrusted()) Status(@"lock.fill", NSColor.systemOrangeColor, L(@"Manca un permesso", @"One permission needed"),
                    L(@"In Accessibilità attiva «iPad 2»: serve al tocco e per collegarsi da solo.", @"Turn on “iPad 2” in Accessibility. It lets touch work and connects the display for you."), L(@"Apri Impostazioni", @"Open Settings"), @selector(openSettings:));
            else if (tries > 0) {
                tries--;
                Status(@"arrow.triangle.2.circlepath", NSColor.secondaryLabelColor, L(@"Collego lo schermo…", @"Connecting the display…"),
                    L(@"Centro di Controllo si apre per un attimo.", @"Control Center opens for a moment."), nil, NULL);
                ConnectDisplay();
            } else Status(@"rectangle.on.rectangle", NSColor.systemOrangeColor, L(@"Scegli «iPad 2»", @"Choose “iPad 2”"),
                    L(@"In Centro di Controllo › Duplica schermo.", @"In Control Center › Screen Mirroring."), nil, NULL);
            up = up && [web run:@""];
            if (!gScreen.running) usleep(300000);
            continue;
        }
        was = YES;
        if (over && !greeted) greeted = gBack = YES;
        if (over && gBack) dispatch_async(dispatch_get_main_queue(), ^{ if (gBack) ShowHome(); gBack = gBack && !gHome.visible; });
        if (over && gSound != gSpeaker) {
            UseSpeaker(gSound);
            up = [web run:[NSString stringWithFormat:@"W.snd=%d", gSound]];
        }
        BOOL mute = gSpeaker && !gNet.sounding;
        if (gWifi && !over) Status(@"arrow.triangle.2.circlepath", NSColor.secondaryLabelColor, L(@"Passo al Wi-Fi…", @"Switching to Wi-Fi…"),
            L(@"Non staccare ancora il cavo.", @"Don't unplug the cable yet."), nil, NULL);
        else Status(@"checkmark.circle.fill", NSColor.systemGreenColor, over ? L(@"Collegato via Wi-Fi", @"Connected over Wi-Fi") : L(@"Collegato", @"Connected"),
            trouble ?: mute ? L(@"Tocca una volta l'iPad per accendere il suono.", @"Tap the iPad once to turn its sound on.") : over && gDevice ? L(@"Ora puoi staccare il cavo.", @"You can unplug the cable now.") :
            L(@"Chiudi questa finestra per scollegare l'iPad.", @"Close this window to disconnect the iPad."), nil, NULL);
        NSString *js = [gScreen nextUpdate:web.blobs lead:web.lead];
        NSString *also = over && gBackward != back ? [NSString stringWithFormat:@";W.back(%d)", back = gBackward] : @""; // dopo l'immagine: un errore non deve fermarla
        CFAbsoluteTime t1 = CFAbsoluteTimeGetCurrent();
        if (js) { sent++; updates++; bytes += web.blobs.length ?: js.length * 3 / 4; }
        BOOL heavy = web.blobs.length > 1 << 16; // via Wi-Fi: meglio aspettare che sia arrivata e mandare poi la più recente
        up = js || also.length ? [web run:[js ?: @"" stringByAppendingString:also]] : [web idle];
        while (up && (int)(sent - web.drawn) > !heavy) up = [web wait]; // aspetta l'iPad: meglio saltare che accumulare ritardo
        CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
        if (js) ipad += t - t1;
        if (getenv("IPAD2_LOG") && t - t0 > 2) {
            fprintf(stderr, "%.1f aggiornamenti/s, %zu KB l'uno, invio+disegno %.0f ms, attesa del suono %.1f s\n", updates / (t - t0),
                    bytes / MAX(updates, 1) / 1024, ipad / MAX(updates, 1) * 1000, gSpeaker && gNet.sounding ? gLater : 0);
            updates = 0; ipad = 0; bytes = 0; t0 = t;
        }
    }
    if (gClose) Touch(gClose, [gScreen origin]); // mai lasciare il mouse premuto
    BOOL left = over && !gWifi;
    if (over && (gQuit || left)) { // se il Wi-Fi cade per poco no: il suono partirebbe all'improvviso dal Mac
        UseSpeaker(NO);
        greeted = NO;
        PutBack();
        dispatch_sync(Desk(), ^{});
    }
    if (up && (gQuit || left)) [web run:[NSString stringWithFormat:@"document.body.innerHTML='<p style=\"color:#888;font:24px sans-serif;text-align:center;padding-top:35%%\">%@</p>'%@",
        // via Wi-Fi il Mac non può spegnere lo schermo dell'iPad, che a batteria si scaricherebbe
        !over ? L(@"Apri «iPad 2» sul Mac", @"Open “iPad 2” on the Mac") : gQuit ? L(@"Scollegato. Premi il tasto in alto per spegnere lo schermo.", @"Disconnected. Press the top button to turn the screen off.") :
        L(@"Collega il cavo per continuare", @"Plug in the cable to continue"), gQuit || !gAuto ? @";if(window.W)W.quit()" : @""]];
    AMDevice d = device ?: gDevice;
    if (up && gQuit && d && (device || !AMDeviceConnect(d))) Ask(d, CFSTR("com.apple.mobile.diagnostics_relay"), @{@"Request" : @"Sleep"}); // schermo spento, come il tasto in alto
    return up && again;
}

// Mai toccare altri iPhone o iPad collegati. Appena rilevato può essere occupato: si riprova per un po'.
static void Consider(AMDevice d, int tries) {
    if (AMDeviceConnect(d)) {
        if (tries) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ Consider(d, tries - 1); });
        return;
    }
    NSString *type = CFBridgingRelease(AMDeviceCopyValue(d, NULL, CFSTR("ProductType")));
    AMDeviceDisconnect(d);
    if (![type hasPrefix:@"iPad2,"]) return;
    gDevice = d;
    if (gAuto) UseWifi(NO);
}
static void DeviceChanged(struct AMNote *n, void *ctx) {
    if (n->msg == 1) Consider(CFRetain(n->device), 20);
    else if (n->msg == 2 && n->device == gDevice) {
        gDevice = NULL;
        if (gAuto && gNet) UseWifi(YES);
    }
}

static void Loop(void) {
    pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
    for (int i = 0; i < 20 && !gDevice && !gQuit; i++) usleep(100000); // se è già attaccato si trova subito: niente avviso inutile
    for (; !gQuit; sleep(gWifi && gNet.ready ? 0 : 1)) @autoreleasepool {
        if (gScreen && CFAbsoluteTimeGetCurrent() - gSeen > (gWifi ? 30 : 10)) { HideHome(); [gScreen close]; gScreen = nil; } // le finestre tornano sul Mac
        if (gWifi && gNet.ready) { while (Mirror(NULL, gNet)) {} continue; }
        if (!gWifi && !gAuto && gNet) { [gNet close]; gNet = nil; } // nessuna porta aperta se non serve
        AMDevice d = gDevice;
        if (!d && gWifi && gNet) {
            Status(@"wifi.exclamationmark", NSColor.systemOrangeColor, L(@"Cerco l'iPad via Wi-Fi…", @"Looking for the iPad on Wi-Fi…"),
                L(@"Se hai chiuso «Mac» sull'iPad, ricollega il cavo.", @"If you closed “Mac” on the iPad, plug the cable back in."), nil, NULL);
            continue;
        }
        if (!d) {
            Status(@"cable.connector", NSColor.systemOrangeColor, L(@"Collega l'iPad", @"Connect the iPad"),
                L(@"Attacca il cavo, poi premi il tasto Home.", @"Plug in the cable, then press Home."), nil, NULL);
            continue;
        }
        if (AMDeviceConnect(d)) continue;
        if ((!AMDeviceIsPaired(d) || AMDeviceValidatePairing(d)) && AMDevicePair(d)) {
            Status(@"hand.tap.fill", NSColor.systemOrangeColor, L(@"Autorizza questo Mac", @"Trust this Mac"),
                L(@"Sull'iPad tocca «Autorizza».", @"On the iPad, tap Trust."), nil, NULL);
        } else {
            void *c = StartService(d, CFSTR("com.apple.webinspector"));
            if (c) {
                Inspector *web = [[Inspector alloc] initWithConnection:c];
                while (Mirror(d, web)) {}
                [web stop];
                AMDServiceConnectionInvalidate(c);
            }
        }
        AMDeviceDisconnect(d);
    }
    [gScreen close];
    dispatch_async(dispatch_get_main_queue(), ^{ [NSApp replyToApplicationShouldTerminate:YES]; });
}

@interface App : NSObject <NSApplicationDelegate>
@end
@implementation App
- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)app { return YES; }
- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    gQuit = YES;
    [gScreen wake];
    // se l'iPad non risponde (icona chiusa, cavo staccato) si esce comunque
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ _exit(0); });
    return NSTerminateLater;
}
// Sull'iPad si apre il profilo con la sola icona «Mac», da confermare lì.
- (void)addIcon:(id)sender {
    AMDevice d = gDevice;
    NSData *profile = [NSData dataWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"Mac" withExtension:@"mobileconfig"]];
    if (!d || !profile) return;
    gHint.stringValue = L(@"Sull'iPad tocca «Installa», poi l'icona «Mac».", @"On the iPad tap Install, then the “Mac” icon.");
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        if (Ask(d, CFSTR("com.apple.mobile.MCInstall"), @{@"RequestType" : @"InstallProfile", @"Payload" : profile})) return;
        dispatch_async(dispatch_get_main_queue(), ^{ gHint.stringValue = L(@"L'iPad non risponde: sbloccalo e riprova.", @"The iPad isn't answering: unlock it and try again."); });
    });
}
- (void)chooseLink:(NSSegmentedControl *)sender {
    gWifi = sender.selectedSegment;
    [gScreen wake];
}
- (void)chooseAuto:(NSButton *)sender {
    gAuto = sender.state;
    [NSUserDefaults.standardUserDefaults setBool:gAuto forKey:@"automatic"];
}
- (void)chooseSound:(NSSegmentedControl *)sender {
    gSound = sender.selectedSegment;
    [NSUserDefaults.standardUserDefaults setBool:gSound forKey:@"sound"];
    [gScreen wake];
}
- (void)hideHome:(id)sender { [gHome orderOut:nil]; }
- (void)showHome:(id)sender { ShowHome(); }
- (void)monitorOnly:(id)sender { PutBack(); } // resta la scrivania, da usare come un monitor qualsiasi
- (void)open:(NSURL *)app window:(id)window {
    [NSWorkspace.sharedWorkspace openApplicationAtURL:app configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:^(NSRunningApplication *a, NSError *e) {
        if (a) dispatch_async(Desk(), ^{
            gFront = a.processIdentifier;
            gWindow = window;
            if (window) AXUIElementPerformAction((__bridge AXUIElementRef)window, kAXRaiseAction);
            Fill(8);
        });
    }];
}
- (void)openTile:(NSButton *)sender { [self open:[NSURL fileURLWithPath:sender.identifier] window:nil]; }
- (void)listOpen:(id)sender {
    dispatch_async(Desk(), ^{
        NSArray *found = OpenWindows();
        dispatch_async(dispatch_get_main_queue(), ^{ gOpen = found; ShowOpen(); });
    });
}
- (void)pickOpen:(NSButton *)sender {
    NSArray *o = gOpen[sender.tag];
    [self open:((NSRunningApplication *)o[0]).bundleURL window:o[1] == NSNull.null ? nil : o[1]];
}
- (void)saveApps:(NSArray *)apps {
    [NSUserDefaults.standardUserDefaults setObject:apps forKey:@"apps"];
    ShowHome();
}
- (void)removeTile:(NSMenuItem *)sender {
    NSMutableArray *apps = [HomeApps() mutableCopy];
    [apps removeObject:sender.representedObject];
    [self saveApps:apps];
}
- (void)addTile:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
    panel.allowedContentTypes = @[UTTypeApplicationBundle];
    panel.allowsMultipleSelection = YES;
    panel.prompt = L(@"Aggiungi", @"Add");
    panel.level = NSModalPanelWindowLevel;
    [NSApp activate];
    [panel beginWithCompletionHandler:^(NSModalResponse answer) {
        NSMutableArray *apps = [HomeApps() mutableCopy];
        if (answer == NSModalResponseOK) for (NSURL *u in panel.URLs) if (![apps containsObject:u.path]) [apps addObject:u.path];
        [self saveApps:apps];
    }];
    NSRect where = [gScreen screen].visibleFrame;
    if (where.size.width) [panel setFrame:NSInsetRect(where, 60, 60) display:YES]; // si sceglie dall'iPad
}
- (void)openSettings:(id)sender {
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"]];
}
@end

// Applicando gli aggiornamenti al fotogramma vecchio si deve ottenere esattamente quello nuovo.
static BOOL CheckCompare(void) {
    enum { W = 400, H = 311 };
    static uint32_t a[H][W], b[H][W];
    int scrolls = 0;
    srandom(1);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) a[y][x] = y % 14 < 4 ? 0xffffff : (uint32_t)(random() % 5) * 0x202020; // righe di «testo»
    for (int n = 0; n < 500; n++) {
        memcpy(b, a, sizeof a);
        if (n % 2) { // scorre una finestra, in su o in giù
            int x0 = random() % 100, x1 = 300 + random() % 100, y0 = random() % 60, y1 = 250 + random() % 61, dy = random() % 121 - 60;
            for (int y = y0; y < y1; y++) for (int x = x0; x < x1; x++)
                b[y][x] = y + dy >= y0 && y + dy < y1 ? a[y + dy][x] : (uint32_t)(random() % 5) * 0x202020;
        }
        for (int k = random() % 4; k > 0; k--) { // cursore, orologio, barra di scorrimento
            int x0 = random() % (W - 20), y0 = random() % (H - 20);
            for (int y = y0; y < y0 + 20; y++) for (int x = x0; x < x0 + 9; x++) b[y][x] = (uint32_t)random();
        }
        if (n % 3 == 0) for (int k = 0; k < 3000; k++) ((uint8_t *)b)[random() % (W * H * 4)] ^= 1; // rumore di compressione
        Delta d = Compare((Pixels){(uint8_t *)a, W * 4}, (Pixels){(uint8_t *)b, W * 4}, W, H, (Box){0, 0, W, H}, MOVING);
        scrolls += d.dy != 0;
        Apply((uint8_t *)a, W * 4, (Pixels){(uint8_t *)b, W * 4}, d);
        int worst = 0;
        for (int i = 0; i < W * H * 4; i++) worst = MAX(worst, abs(((uint8_t *)a)[i] - ((uint8_t *)b)[i]));
        if (worst > MOVING || d.count > ZONES) { printf("confronto: caso %d errato (dy %d, zone %d, errore %d)\n", n, d.dy, d.count, worst); return NO; }
    }
    printf("confronto: 500 casi esatti, %d scorrimenti riconosciuti su 250\n", scrolls);
    return scrolls > 200;
}

// ./ipad2 --check: confronto esatto e ricevitore che si accende, senza iPad
static int Check(void) {
    if (!CheckCompare()) return 1;
    Screen *s = [[Screen alloc] initWithWidth:1024 height:748];
    printf("ricevitore AirPlay: %s\n", s ? "OK" : "FALLITO");
    BOOL ok = [s check];
    [s close];
    return !ok;
}

// Dall'altra parte c'è prove/wifi.js, con il codice vero della pagina: ogni messaggio deve arrivare intero e nell'ordine.
static int CheckWifi(void) {
    Wireless *web = [Wireless new];
    printf("%s\n", web.invitation.UTF8String);
    fflush(stdout);
    for (int i = 0; i < 200 && !web.ready; i++) usleep(50000);
    BOOL ok = [web attach] && [web run:@"W.use=1;window.sum=0;R=function(){return'7x'+(window.B?B.length:0)+'x'+sum}"];
    unsigned sum = 0;
    for (int n = 1; ok && n < 400000; n = n * 3 + 1) {
        NSMutableData *d = [NSMutableData dataWithLength:n];
        arc4random_buf(d.mutableBytes, n);
        for (int i = 0; i < n; i++) sum = (sum * 31 + ((uint8_t *)d.bytes)[i]) % 65521;
        [web.blobs appendData:d];
        ok = [web run:@"for(var i=0;i<B.length;i++)sum=(sum*31+B[i])%65521"];
        for (int i = 0; ok && i < 20 && (web.height != n || web.drawn != sum); i++) ok = [web wait];
        ok = ok && web.width == 7 && web.height == n && web.drawn == sum;
    }
    printf("%s\n", ok ? "OK" : "FALLITO");
    fflush(stdout);
    getchar(); // le prove di attacco continuano finché di là non hanno finito
    return !ok;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "--check-wifi")) return CheckWifi();
        [NSApplication sharedApplication];
        if (argc > 1 && !strcmp(argv[1], "--check")) {
            dispatch_async(dispatch_get_global_queue(0, 0), ^{ exit(Check()); });
            [NSApp run];
        }
        if (!LoadMobileDevice()) { fprintf(stderr, "MobileDevice.framework non disponibile\n"); return 1; }
        NSApp.activationPolicy = NSApplicationActivationPolicyRegular;
        App *app = [App new];
        NSApp.delegate = app;
        gItalian = [NSBundle.mainBundle.preferredLocalizations.firstObject hasPrefix:@"it"];
        NSMenu *(^menu)(NSString *) = ^(NSString *title) {
            NSMenuItem *item = [NSMenuItem new];
            item.submenu = [[NSMenu alloc] initWithTitle:title];
            [NSApp.mainMenu addItem:item];
            return item.submenu;
        };
        NSApp.mainMenu = [NSMenu new];
        NSMenu *own = menu(@NAME), *windows = menu(L(@"Finestra", @"Window"));
        [own addItemWithTitle:L(@"Informazioni su iPad 2", @"About iPad 2") action:@selector(orderFrontStandardAboutPanel:) keyEquivalent:@""];
        [own addItem:NSMenuItem.separatorItem];
        [own addItemWithTitle:L(@"Nascondi iPad 2", @"Hide iPad 2") action:@selector(hide:) keyEquivalent:@"h"];
        [own addItemWithTitle:L(@"Esci da iPad 2", @"Quit iPad 2") action:@selector(terminate:) keyEquivalent:@"q"];
        [windows addItemWithTitle:L(@"Riduci a icona", @"Minimize") action:@selector(performMiniaturize:) keyEquivalent:@"m"];
        [windows addItemWithTitle:L(@"Chiudi e scollega", @"Close and Disconnect") action:@selector(performClose:) keyEquivalent:@"w"];
        gAuto = [NSUserDefaults.standardUserDefaults boolForKey:@"automatic"];
        gSound = [NSUserDefaults.standardUserDefaults boolForKey:@"sound"];
        NSWindow *window = StatusWindow();
        Status(@"ellipsis", NSColor.secondaryLabelColor, L(@"Avvio…", @"Starting…"), L(@"Cerco l'iPad.", @"Looking for the iPad."), nil, NULL);
        [window center];
        [window makeKeyAndOrderFront:nil];
        [NSApp activate];
        // senza questo macOS rallenta l'app quando la finestra è coperta
        id activity = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep reason:@"schermo iPad"];
        KeepAudio();
        AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)@{(__bridge id)kAXTrustedCheckOptionPrompt : @YES}); // la richiesta compare solo se manca il permesso
        void *subscription;
        AMDeviceNotificationSubscribe(DeviceChanged, 0, 0, NULL, &subscription);
        FindKeys();
        [NSThread detachNewThreadWithBlock:^{ Loop(); }];
        [NSApp run];
        (void)activity;
    }
}
