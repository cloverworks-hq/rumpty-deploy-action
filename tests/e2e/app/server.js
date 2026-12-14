// Tiny app for the end-to-end test: serves "hello from rumpty <version>".
const http = require("http");
const fs = require("fs");
const path = require("path");

const version = fs.readFileSync(path.join(__dirname, "version.txt"), "utf8").trim();
const port = Number(process.env.PORT || 3000);

http
  .createServer((req, res) => {
    res.writeHead(200, { "content-type": "text/plain" });
    res.end(`hello from rumpty ${version}\n`);
  })
  .listen(port, "127.0.0.1", () => console.log(`listening on 127.0.0.1:${port}`));
