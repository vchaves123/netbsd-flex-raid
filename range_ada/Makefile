# NetBSD kernel module written in Ada with a thin C layer.
S?=		/usr/src/sys
GNAT_CC?=	/usr/pkg/gcc14-gnat/bin/gcc

KMOD=	range_ada
SRCS=	range_glue.c
OBJS+=	range_check.o
NOMAN=	1

# Kernel code must not use the red zone, FPU/SIMD registers or PIC.
ADAFLAGS=	--RTS=${.CURDIR}/rts -O2 -gnatwa -gnatw.X -gnatwe -gnato \
		-fno-pic -fno-pie -fno-stack-protector \
		-fno-omit-frame-pointer -fno-asynchronous-unwind-tables \
		-mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -mno-avx \
		-msoft-float

range_check.o: range_check.adb range_check.ads gnat.adc rts/adainclude/system.ads
	cd ${.CURDIR} && ${GNAT_CC} -c ${ADAFLAGS} range_check.adb -o ${.OBJDIR}/range_check.o

CLEANFILES+=	range_check.ali

.include <bsd.kmodule.mk>
