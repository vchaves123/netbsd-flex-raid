/*
 * Thin C layer for range_ada, a test module for Ada run-time checks.
 *
 *	modload -i value=5 ./range_ada.kmod	accepted
 *	modload -i value=42 ./range_ada.kmod	PANICS THE KERNEL on purpose
 */
#include <sys/param.h>
#include <sys/module.h>
#include <sys/systm.h>

#include <prop/proplib.h>

MODULE(MODULE_CLASS_MISC, range_ada, NULL);

/* Implemented in range_check.adb. */
int	range_ada_convert(int);

/* Called from Ada when a run-time check fails. */
void	__gnat_last_chance_handler(const char *, int) __dead;

void
__gnat_last_chance_handler(const char *file, int line)
{

	panic("range_ada: Ada check failed at %s:%d", file, line);
}

static int
range_ada_modcmd(modcmd_t cmd, void *arg)
{
	prop_dictionary_t props = arg;
	int value = 0;

	switch (cmd) {
	case MODULE_CMD_INIT:
		if (props != NULL)
			(void)prop_dictionary_get_int(props, "value", &value);
		printf("range_ada: converting %d\n", value);
		printf("range_ada: accepted %d\n", range_ada_convert(value));
		return 0;
	case MODULE_CMD_FINI:
		return 0;
	default:
		return ENOTTY;
	}
}
