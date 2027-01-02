# The flexraid kernel module: the RAID core in Ada and a thin C layer.
S?=		/usr/src/sys
GNAT_CC?=	/usr/pkg/gcc14-gnat/bin/gcc
CORE=		${.CURDIR}/../raid/core
RTS=		${.CURDIR}/../hello_ada/rts
ADC=		${.CURDIR}/../hello_ada/gnat.adc

KMOD=	flexraid
SRCS=	flexraid_glue.c
NOMAN=	1

CORE_UNITS=	raid-layout raid-tables raid-metadata raid-parity raid-data \
		raid-engine raid-assembly raid-volume \
		raid-journal raid-map raid-service
OBJS+=		${CORE_UNITS:S,$,.o,} raid-memory.o raid-io.o flexraid_core.o

# Kernel code must not use the red zone, FPU/SIMD registers or PIC.
ADAFLAGS=	--RTS=${RTS} -gnatec=${ADC} -I${CORE} -I${.CURDIR} \
		-O2 -gnat2022 -gnatwa -gnatw.X -gnatwJ -gnatwe -gnato \
		-fno-pic -fno-pie -fno-stack-protector \
		-fno-omit-frame-pointer -fno-asynchronous-unwind-tables \
		-mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -mno-avx \
		-msoft-float -fstack-usage

SPECS!=		echo ${CORE}/*.ads ${.CURDIR}/*.ads
.for unit in ${CORE_UNITS}
${unit}.o: ${CORE}/${unit}.adb ${SPECS}
	${GNAT_CC} -c ${ADAFLAGS} ${CORE}/${unit}.adb -o ${unit}.o
.endfor
raid-memory.o: ${SPECS}
	${GNAT_CC} -c ${ADAFLAGS} ${CORE}/raid-memory.ads -o raid-memory.o
# A generic is compiled where it is used.
flexraid_core.o: ${CORE}/raid-assembly.adb
.for unit in raid-io flexraid_core
${unit}.o: ${.CURDIR}/${unit}.adb ${SPECS}
	${GNAT_CC} -c ${ADAFLAGS} ${.CURDIR}/${unit}.adb -o ${unit}.o
.endfor

CLEANFILES+=	*.ali *.su

.include <bsd.kmodule.mk>
