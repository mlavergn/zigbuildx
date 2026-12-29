#!/bin/bash

# Another package of this name may have taken the PATH entry since: it is removed only while it is this one's.
if [ "$(cat "/etc/paths.d/{name}" 2>/dev/null)" = "{location}/bin" ]; then
	sudo rm "/etc/paths.d/{name}"
fi
sudo rm -r "{location}"
sudo pkgutil --forget "{identifier}"
