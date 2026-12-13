#!/bin/sh

[ "$DSL_NOTIFICATION_TYPE" = "DSL_INTERFACE_STATUS" ] || exit 0

. /lib/functions.sh

logger -t dsl-hotplug "status=$DSL_INTERFACE_STATUS mode=$DSL_TC_MODE"
