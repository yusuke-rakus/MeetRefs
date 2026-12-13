import { describe, it, expect } from "vitest";
import { meeting, leavesMeeting } from "./meeting";
import { validCard } from "./session";
describe("meeting scope", () => {
  it("accepts just the meeting URL and stops on navigation", () => {
    const room = "abc-defg-hij";
    const url = "https://meet.google.com/" + room;
    expect(meeting(url + "?authuser=2")).toBe(room);
    expect(
      meeting("https://meet.google.com.example.com/" + room),
    ).toBeUndefined();
    expect(meeting("https://meet.google.com/")).toBeUndefined();
    expect(leavesMeeting(room, { url: url + "?authuser=2" })).toBe(false);
    expect(leavesMeeting(room, { url: "https://example.com" })).toBe(true);
    expect(
      leavesMeeting(room, { url: "https://meet.google.com/xyz-abcd-xyz" }),
    ).toBe(true);
    expect(leavesMeeting(room, { status: "loading" })).toBe(true);
  });
});
it("accepts public HTTPS sources and limits card text", () => {
  const card = {
    summary: "富士山の標高は3776メートルです。",
    source: "山の標高",
    url: "https://example.org/guide",
  };
  expect(validCard(card)).toBe(true);
  expect(validCard({ ...card, summary: "長".repeat(101) })).toBe(false);
  expect(validCard({ ...card, source: "" })).toBe(false);
  for (const url of [
    "relative.html",
    "https://localhost/",
    "https://127.0.0.1/",
    "http://events.example.org",
    "https://user@events.example.org/",
    "https://events.example.org\\@evil.com",
    "javascript:alert(1)",
  ]) {
    expect(validCard({ ...card, url })).toBe(false);
  }
});
