#!/usr/bin/env python3
"""Weekly Album Roundup - searches Spotify for new artists and creates a playlist."""
import os, sys, json, re, time
from pathlib import Path
from datetime import datetime
import urllib.request, urllib.parse, urllib.error

home = Path.home()
TODAY = datetime.now().strftime("%Y-%m-%d")

# === AUTH ===
client_id = (home / ".spotify_client_id").read_text().strip()
client_secret = (home / ".spotify_client_secret").read_text().strip()
refresh_token = (home / ".spotify_refresh_token").read_text().strip()

def spotify_request(url, method="GET", data=None, headers_extra=None):
    """Make a Spotify API request with error handling."""
    headers = {"Authorization": f"Bearer {access_token}"}
    if headers_extra:
        headers.update(headers_extra)
    req = urllib.request.Request(url, method=method)
    for k, v in headers.items():
        req.add_header(k, v)
    if data:
        req.data = json.dumps(data).encode()
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read().decode())
    except urllib.error.HTTPError as e:
        body = e.read().decode() if e.fp else ""
        print(f"  HTTP {e.code}: {body[:200]}")
        return None
    except Exception as e:
        print(f"  Error: {e}")
        return None

def get_access_token():
    """Get fresh access token from refresh token."""
    data = urllib.parse.urlencode({
        "grant_type": "refresh_token",
        "refresh_token": refresh_token,
        "client_id": client_id,
    }).encode()
    req = urllib.request.Request("https://accounts.spotify.com/api/token", data=data, method="POST")
    req.add_header("Content-Type", "application/x-www-form-urlencoded")
    # Add basic auth
    import base64
    auth = base64.b64encode(f"{client_id}:{client_secret}".encode()).decode()
    req.add_header("Authorization", f"Basic {auth}")
    with urllib.request.urlopen(req, timeout=30) as resp:
        result = json.loads(resp.read().decode())
    return result["access_token"]

access_token = get_access_token()
print("✓ Got access token")

# === LOAD FEATURED ARTISTS ===
featured_file = home / ".hermes/skills/automation/weekly-album-roundup/featured_artists.txt"
excluded_artists = set()
if featured_file.exists():
    for line in featured_file.read_text().splitlines():
        if ":" in line and not line.startswith("#"):
            genre, artists = line.split(":", 1)
            for a in artists.split(","):
                excluded_artists.add(a.strip().lower())
print(f"✓ Loaded {len(excluded_artists)} previously featured artists to exclude")

# === SPAM/UTILITY TRACK FILTER ===
SPAM_KEYWORDS = ["24/7", "radio", "mix -", "continuous mix", "sleep", "study", "relaxation",
                 "meditation", "ambient", "background", "lofi", "lo-fi", "workout", "focus",
                 "chillhop", "white noise", "nature sounds"]

def is_spam(title, album):
    combined = (title + " " + album).lower()
    return any(kw in combined for kw in SPAM_KEYWORDS)

# === CANDIDATE ARTISTS PER GENRE ===
# Picked from external release calendars, filtered against featured_artists.txt
candidates = {
    "Death Metal": ["Cryptic Shift", "Immolation", "Archspire", "Fires in the Distance", 
                    "Sallow Moth", "Frozen Soul", "Nothingness", "Left To Die", 
                    "Funebrarum", "Nervosa", "Kanonenfieber", "Inferi"],
    "Power Metal": ["Brothers Of Metal", "Crownshift", "Shadowborne", "Mob Rules",
                    "Burning Sun", "Ristridi", "Rage", "Wonders"],
    "Neo Soul": ["Thundercat", "Syd", "Yaya Bey", "Nick Hakim", "DJ Harrison",
                 "Baby Rose", "GENA", "Tiana Major9", "Arima Ederra", "Tom Misch"],
    "Alternative R&B": ["Samba Jean-Baptiste", "Wesley Joseph", "Samara Cyn", 
                        "Choker", "Brent Faiyaz", "ABHIR", "Odeal", "Mack Keane",
                        "Puma Blue", "girlsweetvoiced"],
    "Synthwave": ["John Carpenter", "Garoad", "The Midnight", "CHROMIA", 
                  "BROOK!", "Le Matos", "Astrale", "F.O.O.L", "Dan Terminus",
                  "Hex Cassette", "Sickbeet"]
}

# === SEARCH SPOTIFY FOR TRACKS ===
all_uris = []
track_info = []
new_featured = {}

for genre, artist_list in candidates.items():
    genre_tracks = []
    new_featured[genre] = []
    
    for artist in artist_list:
        if len(genre_tracks) >= 3:
            break
        if artist.lower() in excluded_artists:
            print(f"  [{genre}] ✗ {artist} (already featured)")
            continue
        
        # Search Spotify for this artist
        query = f"artist:{artist}"
        params = urllib.parse.urlencode({"q": query, "type": "track", "limit": 10})
        url = f"https://api.spotify.com/v1/search?{params}"
        result = spotify_request(url)
        
        if not result or not result.get("tracks", {}).get("items"):
            print(f"  [{genre}] ✗ {artist} (no results)")
            continue
        
        tracks = result["tracks"]["items"]
        
        # Filter: verify artist name matches, no spam
        valid_tracks = []
        for t in tracks:
            primary_artist = t["artists"][0]["name"]
            title = t["name"]
            album = t["album"]["name"]
            release_date = t["album"].get("release_date", "")[:4]
            
            # Verify artist match (case-insensitive, fuzzy)
            if artist.lower() not in primary_artist.lower() and primary_artist.lower() not in artist.lower():
                continue
            if is_spam(title, album):
                continue
            valid_tracks.append((t, primary_artist, title, album, release_date))
        
        if not valid_tracks:
            print(f"  [{genre}] ✗ {artist} (no valid tracks after filtering)")
            continue
        
        # Pick the most recent valid track
        valid_tracks.sort(key=lambda x: x[4], reverse=True)
        track, primary_artist, title, album, year = valid_tracks[0]
        
        genre_tracks.append(track["uri"])
        track_info.append({
            "genre": genre,
            "artist": primary_artist,
            "track": title,
            "album": album,
            "year": year,
            "uri": track["uri"]
        })
        new_featured[genre].append(primary_artist)
        excluded_artists.add(primary_artist.lower())
        print(f"  [{genre}] ✓ {primary_artist} - {title} ({year})")
    
    all_uris.extend(genre_tracks)
    print(f"  [{genre}] Total: {len(genre_tracks)} tracks\n")

print(f"\n=== TOTAL: {len(all_uris)} tracks across {len(track_info)} entries ===")

if len(all_uris) < 10:
    print("WARNING: Less than 10 tracks found. Proceeding anyway...")

# === CREATE PLAYLIST ===
playlist_name = f"Weekly Roundup - {TODAY}"
playlist_desc = f"Discovery-focused weekly roundup. Genres: Death Metal, Power Metal, Neo Soul, Alt R&B, Synthwave. Built {TODAY}."

pl_data = {"name": playlist_name, "description": playlist_desc, "public": False}
pl = spotify_request("https://api.spotify.com/v1/me/playlists", method="POST", data=pl_data)

if not pl or "id" not in pl:
    print("ERROR: Failed to create playlist!")
    # Try getting fresh token and retry
    access_token = get_access_token()
    pl = spotify_request("https://api.spotify.com/v1/me/playlists", method="POST", data=pl_data)
    if not pl or "id" not in pl:
        print("FATAL: Could not create playlist after retry.")
        sys.exit(1)

playlist_id = pl["id"]
playlist_url = pl["external_urls"]["spotify"]
print(f"\n✓ Created playlist: {playlist_name}")
print(f"  URL: {playlist_url}")

# === ADD TRACKS ===
add_data = {"uris": all_uris}
add_resp = spotify_request(
    f"https://api.spotify.com/v1/playlists/{playlist_id}/items",
    method="POST",
    data=add_data
)

if add_resp and (add_resp.get("snapshot_id") or add_resp.get("uri")):
    print(f"✓ Added {len(all_uris)} tracks to playlist!")
else:
    print(f"Add response: {json.dumps(add_resp, indent=2)[:500]}")
    # Try again with fresh token
    access_token = get_access_token()
    add_resp = spotify_request(
        f"https://api.spotify.com/v1/playlists/{playlist_id}/items",
        method="POST",
        data=add_data
    )
    if add_resp and (add_resp.get("snapshot_id") or add_resp.get("uri")):
        print(f"✓ Added {len(all_uris)} tracks to playlist (retry)!")
    else:
        print(f"ERROR adding tracks: {json.dumps(add_resp, indent=2)[:500]}")

# === UPDATE FEATURED ARTISTS FILE ===
existing = featured_file.read_text() if featured_file.exists() else "# Weekly Roundup - Featured Artists Tracker\n"
update_line = f"\n# Weekly Roundup - {TODAY}\n"
for genre, artists in new_featured.items():
    if artists:
        update_line += f"{genre}: {', '.join(artists)}\n"

with open(featured_file, 'w') as f:
    f.write(existing.rstrip() + "\n" + update_line)
print(f"✓ Updated featured_artists.txt")

# === FINAL REPORT ===
print(f"\n{'='*60}")
print(f"📀 PLAYLIST: {playlist_url}")
print(f"📝 {len(all_uris)} tracks across {len(set(t['genre'] for t in track_info))} genres")
print(f"📅 Date: {TODAY}")
print(f"\n=== TRACK LISTING ===")
for t in track_info:
    print(f"  [{t['genre']}] {t['artist']} - {t['track']} ({t['year']})")
print(f"{'='*60}")