<!--
SPDX-FileCopyrightText: 2026 mokume-metal
SPDX-License-Identifier: MIT
-->

`mokume mcp` は、在らない道具の名前で `tools/call` を呼ばれると、道具の結果 (`isError: true`) ではなく JSON-RPC の誤り (`-32602`) で答えるようになった。MCP の仕様どおりの答え方で、繋いだ側は「道具が失敗した」と「その道具は無い」を文面によらず見分けられる。誤りの `message` は、これまでと同じ `There is no such tool: <名前>` を言う。

在る道具への引数の誤り (知らない引数の名前・型の違う値) は、これまでどおり `isError: true` の結果で返る。在らない道具への答えを `isError` の文面から読んでいたクライアントは、代わりに `error` を読む。
