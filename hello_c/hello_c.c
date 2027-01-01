/*
 * Minimal NetBSD kernel module in plain C.
 * Validates the build and load environment before adding Ada.
 */
#include <sys/param.h>
#include <sys/module.h>
#include <sys/systm.h>

MODULE(MODULE_CLASS_MISC, hello_c, NULL);

static int
hello_c_modcmd(modcmd_t cmd, void *arg)
{

	switch (cmd) {
	case MODULE_CMD_INIT:
		printf("hello_c: loaded\n");
		return 0;
	case MODULE_CMD_FINI:
		printf("hello_c: unloaded\n");
		return 0;
	default:
		return ENOTTY;
	}
}
