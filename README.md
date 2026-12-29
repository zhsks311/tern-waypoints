# Waypoints for Tern

English | [한국어](README.ko.md)

**A [Tern](https://stencil.so/tern) plugin that takes you back to anything you said in an [omp](https://omp.sh) chat.**

<img src="demo.png" width="800" alt="An omp chat in Tern. A box at the top shows the message being answered. On the right there is a line of dots with one of them lit. Pointing at a group of five has opened a list of five messages and the times they were sent">

- **One dot per message.** Every message you sent gets a dot on the right edge. Point at a dot to see what you said and when. Click it to go there.
- **You see where you are.** The dot of the message you are reading lights up as you scroll.
- **You see which message is being answered.** When one of your messages scrolls off the top, it stays there in a box. Click the box to go back to it, and click again to go one message further up.
- **Long chats stay tidy.** When the dots run out of room, the oldest ones fold into groups of five or more. Point at a group for a list, then click a line.

## Get started

You need Tern with omp, and [Git](https://git-scm.com). Tested with Tern 1.0.4 and omp 19.8.15 on Windows 11. Not tested on macOS yet.

1. Run this in Tern:

   ```sh
   tern plugin install github.com/zhsks311/tern-waypoints
   ```

   It prints a line that starts with `installed waypoints`.

2. Open an omp chat that has a few of your messages and is longer than the screen. Each of your messages has a dot on the right. You are at the end of the chat, so the bottom dot is lit.

3. Click a dot further up. The chat goes back to that message, and its dot lights up. Click the bottom dot to return to your latest message.

If there are no dots, open **Plugins** in Tern's settings. Waypoints should say **Ready**. You can also install from there: paste `github.com/zhsks311/tern-waypoints` into the **Install…** field and press **Install**.

Next, you can [line the dots up with the scrollbar](#line-the-dots-up-with-the-scrollbar).

## Line the dots up with the scrollbar

The dots start out evenly spaced. Switch the layout to see where in the chat each message sits.

1. Open an omp chat that is long enough to scroll.
2. Open the command palette (`Ctrl+Shift+P`, or `⌘K` on a Mac) and run **Switch dot layout**.

Each dot moves to where its message sits on the scrollbar. Only dots that would touch fold together, so a number shows how many messages are in that spot. This layout stays until you run the command again.

## Update

```sh
tern plugin install github.com/zhsks311/tern-waypoints --force
```

## Remove

```sh
tern plugin remove waypoints
```

## Good to know

- After omp compacts a long chat, it no longer shows the older part. Messages in that part have no dot.
- At the very end of a chat Tern cannot scroll any further. If the last few messages are short, the last dot may stay lit even when you click the one before it.
- While the dots are showing, Tern's own message marks on the scrollbar are hidden. The scrollbar itself still works.

## What it runs, contacts and writes

- **Runs:** `tern ctl`, Tern's own command, to find the chat on the screen and to scroll it.
- **Reads:** the messages you sent in the chat you have open, only to show them in the pinned box and the lists.
- **Contacts:** nothing.
- **Writes:** two small files in the plugin's data folder in Tern (`%LOCALAPPDATA%\Tern\plugin-data\waypoints` on Windows). `scroll.txt` holds the last scroll command and `kv.json` holds the dot layout you picked. Neither holds your messages. Removing the plugin leaves this folder in place.

## License

[MIT](LICENSE)
