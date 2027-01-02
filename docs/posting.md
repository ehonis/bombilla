# Accounts and posting

Bombilla posts finished videos to your own accounts. Sign in once under
**Share › Accounts** (also **Bombilla › Accounts**), then use **Share › Post** (⇧⌘P).

## Once for each platform: a developer app

Each platform wants a free developer app that belongs to you. Press **Set up**
beside a platform: the steps are there, with buttons that open each page and
copy what to paste. At the end you put the app's two keys in Bombilla. They go into this
Mac's Keychain.

| | What you make | Redirect address | Permissions |
|---|---|---|---|
| YouTube | A Google Cloud project with YouTube Data API v3 and a **Desktop app** client | none | `youtube.upload`, `youtube.readonly` |
| Instagram | A Meta app with *Manage messaging & content on Instagram*, set up with **Facebook login** | none, while the app is in Development mode | `instagram_basic`, `instagram_content_publish`, `pages_show_list`, `pages_read_engagement` |
| TikTok | A TikTok app in **Sandbox**, with Login Kit and Content Posting API | `http://127.0.0.1:*/callback/` | `user.info.basic`, `video.upload` |

Good to know:

- **YouTube:** use the Google account that owns the channel. A project left in
  *Testing* ends your sign-in every 7 days: choose the *Personal* audience, or press
  *Publish app*.
- **Instagram:** needs a Creator or Business account linked to a Facebook Page. The
  Page can be empty. Meta takes a video straight from a Mac only that way.
- **TikTok:** add your account as a target user of the sandbox. It can take an hour
  to show.

## Signing in

**Connect** opens the platform's own page in your browser. Bombilla never sees
your password. Leave every permission ticked. Afterwards the account is listed with
its name, and stays signed in through restarts and updates.

When a sign-in ends or a permission is missing, the account says so and has a
**Reconnect** button. **Sign out** removes it from this Mac and tells the platform.

## Without an account

Under **Share › Export**, **Share…** beside a recent export sends the file with AirDrop, Messages or whatever this Mac
shares with. It can also be dragged out, and a right-click has the rest. A draft can be written before an account is connected.

## Posting

1. **Choose a video…** or **Export and start draft**. To add an export to an open draft, choose **Export this film…**
   (**Export settings…** once it has a video).
   Add a vertical and a horizontal version and each platform gets the one of its
   shape: vertical for Instagram, TikTok and Shorts, horizontal for a regular
   YouTube video. You can change that on each platform's card.
2. **Write the caption once.** *Its own caption* gives one platform a different one.
3. **Read what each card says.** A triangle stops the post and says what to change.
   The finished film plays beside the draft. If it was cut after the export, the draft says so, and **Update video**
   makes the film again as a new file beside the old one and puts that in the draft. The old file stays.
4. **Review and post…** shows account, file, caption and who can see it. Only
   **Post** on that sheet sends it.

You can go on editing while it goes up. The Mac stays awake for it.

### A Short and a long video together

Add both files to one post. Below the YouTube card, **Add destination** offers the second one,
such as **YouTube Short**. Each card has its own video, who can see it, and if you like
its own title and caption. YouTube decides by the file: vertical or square and up to
3 minutes is a Short.

### Several at once: the queue

**Share › Queue** takes any number of videos. **Add videos…** (or dropping files there)
makes a post of each with the file's name as its title; **Edit** opens one to write its
title and caption. **Queue** puts a draft there too. **Review and post…**
shows every upload with its account, file, caption and who can see it, and one click on
that sheet sends them.

They go up one after the other, in the order of the queue, so keep Bombilla open. When it
closes, or the connection is gone for long, **Resume all** takes it from there. A post that cannot go
yet says why and stays in the queue; the others go.

### Going public later

For YouTube, **Public at a set time** uploads the video as private, and YouTube makes it
public at that time, even if this Mac is off. To change the time afterwards use YouTube Studio.
Instagram and TikTok have no such thing for an app like this one.

- **YouTube** starts as *Only you*. A vertical video of up to 3 minutes becomes a Short.
- **Instagram** posts a Reel that is public at once: Instagram has no private posts to try
  with. It takes a few minutes to prepare the video before it is out.
- **TikTok** gets a draft. Your phone says that a video is in your inbox: open it there,
  paste the caption (*Copy caption* on the post's card) and post it. TikTok lets an app
  hand over the video but not its caption, and takes five drafts in 24 hours that were not
  posted yet. The card says *Posted* once you have. TikTok gives no link to it.

**If something goes wrong**, only that platform stops, and its card says why. *Try
again* goes on where it stopped. When the last answer was lost, the card says *Status
unknown*, and *Check again* asks the platform without sending anything. If the platform
cannot say either, look there before you choose *Not on YouTube? Send again…* (or the same for your platform).

Everything you sent stays in the list on the left, with its links.

## What an agent can do

An agent can stage a post (`post_prepare`), show it to you (`ui_post`) and read what
became of it. If it changes a draft you have open, the window says so, and what you wrote stays. If it discards one while you write in it, prepares it again or removes the destination you are writing in, **Keep as a new draft** keeps your text, and no agent can post that draft until you choose this or **Discard**. The same happens when you add or remove a destination while an agent prepares the draft again. Staging never posts.

Whether it can also post is up to you, for each account, under **Bombilla › Accounts**:

| Agents | What happens |
|---|---|
| **Draft only** | You send every post. This is how it starts |
| **Post after my review** | The agent stages it, you open it under Share and scroll to its end, and then you can say "post it". If the draft changes after that, you look again |
| **Post when I ask, even unseen** | The same, and "stage and post" sends it in one go |

Beside it you choose who may see what an agent posts on YouTube (private only at first; a time to
go public counts as public) and how many it may post in 24 hours. Instagram has no private posts:
what an agent posts there is public at once.

The Mac tells you when an agent posts, and **Stop** under Share › Sent ends an upload that is still going. The post
keeps who sent it and what you had said, in the agent's words. An agent cannot change these
choices, send the same file to an account twice, or go on with something that failed or that you stopped. Bombilla
can only take the agent's word that you asked, so choose what you would be fine with if it
misunderstood you.

## What is kept where

Tokens and client secrets are in the macOS Keychain and nowhere else. The
names you see are in `accounts.json` in the settings folder, and your posts in `posts`
beside it. Agents can see
those names and whether an account works (`account_list`), and can neither sign
in nor read a key.

If macOS asks whether Bombilla may use its Keychain item after an update, the
app was built without a certificate. See `scripts/build-app.sh`.
