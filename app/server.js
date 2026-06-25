const express = require("express");
const os = require("os");

const app = express();
const PORT = process.env.PORT || 3000;

app.use(express.json());
app.use(express.static("public"));

// Health check endpoint (used by ALB / monitoring)
app.get("/health", (req, res) => {
  res.status(200).json({ status: "healthy", timestamp: new Date().toISOString() });
});

// Info endpoint — returns runtime metadata
app.get("/api/info", (req, res) => {
  res.json({
    app: "cloud-deploy-demo",
    version: process.env.APP_VERSION || "1.0.0",
    environment: process.env.NODE_ENV || "production",
    hostname: os.hostname(),
    uptime: process.uptime(),
    platform: os.platform(),
    nodeVersion: process.version,
    timestamp: new Date().toISOString(),
  });
});

// Root — serve index.html
app.get("/", (req, res) => {
  res.sendFile(__dirname + "/public/index.html");
});

app.listen(PORT, "0.0.0.0", () => {
  console.log(`Server running on port ${PORT}`);
});

module.exports = app;
