/*
 * Thin C layer between the NetBSD kernel and the Ada code.
 * It wraps macros and variadic functions that Ada cannot import directly.
 */
#include <sys/param.h>
#include <sys/module.h>
#include <sys/systm.h>

MODULE(MODULE_CLASS_MISC, hello_ada, NULL);

/* Implemented in hello.adb. */
int	hello_ada_init(void);
void	hello_ada_fini(void);

/* Called from Ada. */
void	hello_glue_log(const char *);
void	__gnat_last_chance_handler(const char *, int) __dead;

void
hello_glue_log(const char *message)
{

	printf("hello_ada: %s\n", message);
}

/* A failed Ada run-time check ends up here. */
void
__gnat_last_chance_handler(const char *file, int line)
{

	panic("hello_ada: Ada check failed at %s:%d", file, line);
}

static int
hello_ada_modcmd(modcmd_t cmd, void *arg)
{

	switch (cmd) {
	case MODULE_CMD_INIT:
		return hello_ada_init();
	case MODULE_CMD_FINI:
		hello_ada_fini();
		return 0;
	default:
		return ENOTTY;
	}
}
