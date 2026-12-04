 ```
  ______     __         __     __    __   
/\  ___\   /\ \       /\ \   /\ "-./  \   Slack \ Vim
\ \___  \  \ \ \____  \ \ \  \ \ \-./\ \   Slack \ Vim
  \/\_____\  \ \_____\  \ \_\  \ \_\ \ \_\   Slack \ Vim
   \/_____/   \/_____/   \/_/   \/_/  \/_/    Slack \ Vim
```

## Disclaimer
* This is my first vim plugin and I know I am probably doing some things wrong, I would love to know how to make this better.
* This project is a work in progress 
* The goal is to write as much as possible of the app in vimscript and to use the outside world as little as possible

## Slack Workspace App

Create an app on your [Slack App Dashboard](https://api.slack.com/apps) (`Create New App` > `From scratch`) and keep it installed only to your own workspace: Slack applies much stricter rate limits on reading history to apps that are distributed to other workspaces.

Go to `OAuth & Permissions`. Under `User Token Scopes` add these scopes

```    
chat:write
team:read
users:read
channels:read
channels:history
groups:read
groups:history
im:read
im:history
mpim:history
mpim:read
```

Optionally also add `channels:write groups:write im:write mpim:write` so slim can mark channels as read on Slack while you read them (clearing them on your other devices). Note these also allow creating and managing channels.

Then `Install to Workspace` (on Enterprise Grid an admin may need to approve it) and copy the `User OAuth Token` (`xoxp-...`).

## Vim Requirements

Vim 8.2 or later with `+conceal`, `+job`, `+timers` and `+channel`. Neovim is not supported yet.

## System Requirements

`curl`

## Installation

Using [Pathogen](https://github.com/tpope/vim-pathogen)
    
    # if you have not used pathogen before add this to your ~/.vimrc
    execute pathogen#infect()

    # clone slim into your bundle dir
    cd ~/.vim/bundle
    git clone https://github.com/Colmbus72/slim.git

## Usage

### Getting started

    # Add this line to your ~/.vimrc to alias the command :Slack
    command! Slack :call slim#StartSlack()

Open vim and run `:Slack`

![login_demo](https://i.imgur.com/xWfQpuE.gif)

Enter your workspace token generated earlier `xoxp-xxx...`, or better, a reference to where you keep it so the token is never written to slim's files:

    Workspace 1 <leader>1: keychain:slim-myworkspace
    Workspace 1 <leader>1: env:SLACK_TOKEN

To store a token in the macOS Keychain (you will be prompted for it):

    security add-generic-password -a "$USER" -s slim-myworkspace -w

**Test that the tokens have the correct permissions by running `tw<CR>`**

Run `:W` to generate all your workspace and channel files and overwrite anything in the .data/workspaces dir. Run it again whenever you join new channels or new people join the workspace.

### Options

    let g:slim_poll_interval = 15   " seconds between checks for new messages in the open channel

### Commands

Mapping | Function 
--- | --- 
`:Slack` | Start slack
`<leader>l` | reload the current channel (new messages also arrive on their own while the Slack tab is visible)
`<leader>c` | change to channel list and start search
`<leader>b` | change to write buffer and insert at the end
`<leader>w` | send entire write buffer to slack as a message (the text stays if sending fails)
`<CR>` | in the channel list, open the channel under the cursor
`<CR>` | on a message, open its thread; the write buffer then replies in the thread
`<BS>` | in a thread, go back to the channel
`<leader>q` | close slack

### Demo
![demo](https://i.imgur.com/LxjkiUa.gif)
