const request = require("supertest");
const app = require("../server");

describe("GET /health", () => {
  it("returns 200 with healthy status", async () => {
    const res = await request(app).get("/health");
    expect(res.statusCode).toBe(200);
    expect(res.body.status).toBe("healthy");
    expect(res.body.timestamp).toBeDefined();
  });
});

describe("GET /api/info", () => {
  it("returns runtime metadata", async () => {
    const res = await request(app).get("/api/info");
    expect(res.statusCode).toBe(200);
    expect(res.body.app).toBe("cloud-deploy-demo");
    expect(res.body.hostname).toBeDefined();
    expect(res.body.nodeVersion).toBeDefined();
    expect(typeof res.body.uptime).toBe("number");
  });
});

describe("GET /", () => {
  it("serves index.html", async () => {
    const res = await request(app).get("/");
    expect(res.statusCode).toBe(200);
    expect(res.headers["content-type"]).toMatch(/html/);
  });
});
