/**
 *  @file       slow-fork.c
 *              A library to preload into daemon, which makes it slow to run its command. The third fork in
 *              daemon's line of processes is the one which runs it.
 *
 *  @author     Wes Garland, wes@distributive.network
 *  @date       Jan 2027
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <unistd.h>

static int forks;

pid_t fork(void)
{
  pid_t (*realFork)(void) = dlsym(RTLD_NEXT, "fork");

  if (++forks == 3)
    usleep(700000);
  return realFork();
}
