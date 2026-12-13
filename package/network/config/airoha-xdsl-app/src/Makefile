CFLAGS += -Wall -Wextra -Werror
LDFLAGS += -lnl-tiny -lubus -lubox -lblobmsg_json

all: airoha-xdsl-d

airoha-xdsl-d: airoha-xdsl-d.c
	$(CC) $(CFLAGS) -o $@ airoha-xdsl-d.c $(LDFLAGS)

clean:
	rm -f airoha-xdsl-d
