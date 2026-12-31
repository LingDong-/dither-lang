SHELL := /bin/bash
INSTALL_DIR ?= /usr/local/bin
ifeq ($(dbg),1)
	OPT = -DDBG -g -O0 -fsanitize=address -fno-omit-frame-pointer
	VM_CHOICE = vm_dbg
else
	OPT = -O3
	VM_CHOICE = vm
endif
config.env:
	@if [ "$$(uname -s)" = "Darwin" ]; then \
	cp config/mac.env config.env;\
	else \
	cp config/linux.env config.env;\
	fi
build/config.h: config.env
	rm -f build/config.h;
	@set -a; \
	. ./config.env; \
	env | grep -E '^DITHER_' | while IFS='=' read -r key val; do \
		case "$$val" in \
			[0-9]*) echo "#define $$key $$val" ;; \
			*) echo "#define $$key \"$$val\"" ;; \
		esac >> build/config.h; \
	done
std_one: build/config.h
	source config.env;\
	cd std/$(src);\
	DEADSTRIP="-fdata-sections -ffunction-sections -Wl,--gc-sections";\
	if [ "$$(uname)" == "Darwin" ]; then\
		DEADSTRIP="-dead_strip";\
	fi;\
	f=dynamic.c;\
	eval "$$(cat cflags.txt)";\
	echo $(src) $$f ":" $$CFLAGS;\
	gcc -include $$DITHER_ROOT/build/config.h $(OPT) $$DEADSTRIP -shared -o $${f%.*}.so -fPIC -fvisibility=hidden $$f $$CFLAGS;
std_all: build/config.h
	for folder in std/*/; do\
		name=$$(basename $$folder);\
		make std_one src=$$name;\
	done;
build/vm: $(wildcard src/*)
	gcc -O3 src/run.c -lm -o build/vm;
build/vm_dbg: $(wildcard src/*)
	gcc $(OPT) src/run.c -lm -o build/vm_dbg;
ir:
	node src/parser.js $(src) -o build/ir.dsm --map build/ir.map;
run_vm: build/vm build/vm_dbg ir
	echo $$DITHER_ROOT;\
	build/$(VM_CHOICE) build/ir.dsm --map build/ir.map;
to_c: ir
	node src/to_c.js build/ir.dsm -o build/out.c;
to_js: ir
	node src/to_js.js build/ir.dsm -o build/out.js;
run_js: to_js
	mkdir -p /tmp/site/examples;\
	cp build/out.js /tmp/site;\
	cp -r examples/assets /tmp/site/examples;\
	cd /tmp/site;\
	echo '<body></body><script src="out.js"></script><script>;;(function(){var script=document.createElement("script");script.onload=function(){var stats=new Stats();document.body.appendChild(stats.dom);stats.dom.style.left=null;stats.dom.style.right=0;requestAnimationFrame(function loop(){stats.update();requestAnimationFrame(loop)});};script.src="//mrdoob.github.io/stats.js/build/stats.min.js";document.head.appendChild(script);})();</script>' > index.html;\
	command -v http-server &> /dev/null && http-server || npx http-server
run_c: build/config.h to_c
	source config.env;\
	eval $$(head -n 1 "build/out.c" | cut -c 3-);\
	echo $$CFLAGS;\
	gcc -include build/config.h -I. $(OPT) build/out.c $$CFLAGS -lm -o build/a.out && build/a.out;
nwedit:
	rm -rf build/nw
	cp -r editor/app build/nw
	echo '{"name":"ide","main":"index.html","window":{"width": 640,"height": 720}}' > build/nw/package.json
	NWJS=../nwjs-sdk/nwjs.app;\
	source config.env;\
	/usr/libexec/PlistBuddy -c "Set :LSFileQuarantineEnabled false" "$$NWJS/Contents/Info.plist";\
	trap '/usr/libexec/PlistBuddy -c "Set :LSFileQuarantineEnabled true" "$$NWJS/Contents/Info.plist"' EXIT;\
	$$NWJS/Contents/MacOS/nwjs build/nw
wkedit:
	cd editor/app;\
	make all;\
	make run;
webedit:
	node editor/site/make_site.js;\
	npx html-minifier-terser build/site.html -o build/site.min.html --collapse-whitespace --minify-js --minify-css
blockedit:
	node editor/blocks/make_site.js;
cmdline:
	cd editor/cmdline && pkg package.json
	@if [ -n "$(INSTALL_DIR)" ]; then \
		dir="$(INSTALL_DIR)"; \
		if [ ! -d "$$dir" ]; then echo "Install directory does not exist: $$dir" >&2; exit 1; fi; \
		if [ -w "$$dir" ] && [ -x "$$dir" ] && { [ ! -e "$$dir/dither" ] || [ -w "$$dir/dither" ]; }; then \
			cp build/dither "$$dir/"; \
		else \
			sudo cp build/dither "$$dir/"; \
		fi; \
	fi
cmdline_%:
	cd editor/cmdline;\
	../../../nodeoff/$*_pkg;\
	sudo cp ../../build/dither /usr/local/bin
profile: ir
	FILENAME=$$(date +%s%N | shasum -a 256 | head -c 10).trace;\
	arch -arm64 zsh -c "xcrun xctrace record --template 'Time Profiler' --output /tmp/$$FILENAME --launch -- build/vm build/ir.dsm"
	open /tmp/$$FILENAME;
website:
	node editor/site/make_editor.js;
	node editor/site/make_widget.js;
	node editor/site/make_index.js;
	node editor/site/make_apidoc.js;
	node editor/blocks/make_site.js;
