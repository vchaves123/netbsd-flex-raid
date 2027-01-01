# NetBSD kernel module written in Ada with a thin C layer.
S?=		/usr/src/sys
GNAT_CC?=	/usr/pkg/gcc14-gnat/bin/gcc

KMOD=	hello_ada
SRCS=	hello_glue.c
OBJS+=	hello.o
NOMAN=	1

# Kernel code must not use the red zone, FPU/SIMD registers or PIC.
ADAFLAGS=	--RTS=${.CURDIR}/rts -O2 -gnatwa -gnatwe -gnato \
		-fno-pic -fno-pie -fno-stack-protector \
		-fno-omit-frame-pointer -fno-asynchronous-unwind-tables \
		-mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -mno-avx \
		-msoft-float

hello.o: hello.adb hello.ads gnat.adc rts/adainclude/system.ads
	cd ${.CURDIR} && ${GNAT_CC} -c ${ADAFLAGS} hello.adb -o ${.OBJDIR}/hello.o

CLEANFILES+=	hello.ali

.include <bsd.kmodule.mk>
