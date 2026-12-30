APP = iPad 2.app
BIN = $(APP)/Contents/MacOS/ipad2
UX  = $(wildcard uxplay/*.c uxplay/*/*.c)
OBJ = $(UX:uxplay/%.c=build/%.o)
BREW = $(shell brew --prefix)/opt
# se nel Portachiavi c'è il certificato locale «iPad 2 firma locale», i permessi restano tra una compilazione e l'altra
SIGN = $(shell security find-certificate -c "iPad 2 firma locale" -Z 2>/dev/null | awk '/SHA-1/{print $$3}')

all: build/airplay.a
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp Info.plist "$(APP)/Contents/"
	cp icona.icns Mac.mobileconfig "$(APP)/Contents/Resources/"
	clang -fobjc-arc -O2 -Wall -Iuxplay ipad2.m build/airplay.a -o "$(BIN)" $(BREW)/openssl@3/lib/libcrypto.a \
		$(BREW)/libplist/lib/libplist-2.0.a -framework AppKit -framework AudioToolbox -framework Carbon -framework CoreAudio -framework CoreMedia \
		-framework CoreVideo -framework ImageIO -framework Network -framework Symbols -framework UniformTypeIdentifiers -framework VideoToolbox
	codesign -fs "$(or $(SIGN),-)" "$(APP)"

build/airplay.a: $(OBJ)
	ar rcs $@ $^

build/%.o: uxplay/%.c
	mkdir -p $(dir $@)
	clang -O2 -w -DNOHOLD -DPLIST_210 -DPLIST_230 -DSYS_ENDIAN_H -Iuxplay -Iuxplay/playfair -Iuxplay/fairplay_v2 -Iuxplay/llhttp -Iuxplay/mdnsd \
		-I$(BREW)/openssl@3/include -I$(BREW)/libplist/include -c $< -o $@

check: all
	"$(BIN)" --check
	@if command -v node >/dev/null; then node prove/gesti.js && node prove/wifi.js "$(BIN)"; else echo "gesti veri e Wi-Fi: saltati, manca node"; fi

install: all
	rm -rf "/Applications/$(APP)"
	cp -R "$(APP)" /Applications/

.PHONY: all check install
