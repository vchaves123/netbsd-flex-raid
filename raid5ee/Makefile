# make test          build and run the tests as an ordinary program
# make kernel-check  compile the model under the kernel restrictions
GNAT_BIN?=	/usr/pkg/gcc14-gnat/bin

KFLAGS=		--RTS=kernel/rts -gnatec=kernel/gnat.adc -Isrc -O2 \
		-gnatwa -gnatw.X -gnatwe -gnato -fno-pic -fno-pie \
		-fno-stack-protector -fno-omit-frame-pointer \
		-fno-asynchronous-unwind-tables -mcmodel=kernel \
		-mno-red-zone -mno-mmx -mno-sse -mno-avx -msoft-float

.PHONY: test kernel-check clean

test:
	mkdir -p build/test
	PATH=${GNAT_BIN}:$$PATH gnatmake -q -Isrc -Itests -D build/test \
	    -o build/test/test_model tests/test_model.adb \
	    -cargs -O2 -gnat2022 -gnata -gnato -gnatwa -gnatwJ -gnatwe
	build/test/test_model

kernel-check:
	mkdir -p build/kernel
	${GNAT_BIN}/gcc -c ${KFLAGS} src/raid5ee-layout.adb \
	    -o build/kernel/raid5ee-layout.o
	${GNAT_BIN}/gcc -c ${KFLAGS} src/raid5ee-zones.adb \
	    -o build/kernel/raid5ee-zones.o
	ld -r -o build/kernel/model.o build/kernel/raid5ee-layout.o \
	    build/kernel/raid5ee-zones.o
	nm -u build/kernel/model.o

clean:
	rm -rf build
	rm -f *.ali
