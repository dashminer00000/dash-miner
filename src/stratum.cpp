#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include "stratum.hpp"
#include "fee.hpp"
#include "fee_account.hpp"

#include <ethash/ethash.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cctype>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

bool hex_char(char c)
{
    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

int hex_value(char c)
{
    if (c >= '0' && c <= '9')
        return c - '0';
    if (c >= 'a' && c <= 'f')
        return c - 'a' + 10;
    if (c >= 'A' && c <= 'F')
        return c - 'A' + 10;
    return -1;
}

bool all_hex(const std::string& text)
{
    if (text.empty())
        return false;
    for (char c : text)
    {
        if (!hex_char(c))
            return false;
    }
    return true;
}

std::string trim(const std::string& text)
{
    size_t a = 0;
    while (a < text.size() && (text[a] == ' ' || text[a] == '\t' || text[a] == '\r' || text[a] == '\n'))
        ++a;
    size_t b = text.size();
    while (b > a && (text[b - 1] == ' ' || text[b - 1] == '\t' || text[b - 1] == '\r' || text[b - 1] == '\n'))
        --b;
    return text.substr(a, b - a);
}

bool decode_hex32(const std::string& hex, uint32_t out[8])
{
    if (hex.size() != 64 || !all_hex(hex))
        return false;
    uint8_t bytes[32];
    for (int i = 0; i < 32; ++i)
    {
        const int hi = hex_value(hex[(size_t)i * 2]);
        const int lo = hex_value(hex[(size_t)i * 2 + 1]);
        if (hi < 0 || lo < 0)
            return false;
        bytes[i] = (uint8_t)((hi << 4) | lo);
    }
    std::memcpy(out, bytes, 32);
    return true;
}

void words_hex(const uint32_t w[8], char out[65])
{
    static const char* digits = "0123456789abcdef";
    const auto* bytes = reinterpret_cast<const uint8_t*>(w);
    for (int i = 0; i < 32; ++i)
    {
        out[i * 2] = digits[bytes[i] >> 4];
        out[i * 2 + 1] = digits[bytes[i] & 15];
    }
    out[64] = 0;
}

bool easier_than_diff1(const uint32_t words[8])
{
    static const uint8_t diff1[32] = {0, 0, 0, 0, 0xff, 0xff};
    const auto* bytes = reinterpret_cast<const uint8_t*>(words);
    for (int i = 0; i < 32; ++i)
    {
        if (bytes[i] > diff1[i])
            return true;
        if (bytes[i] < diff1[i])
            return false;
    }
    return false;
}

bool same_words(const uint32_t a[8], const ethash_hash256& b)
{
    return std::memcmp(a, b.word32s, 32) == 0;
}

std::string json_string(const std::string& text, const char* key)
{
    const std::string pattern = std::string("\"") + key + "\"";
    const size_t key_at = text.find(pattern);
    if (key_at == std::string::npos)
        return {};
    const size_t colon = text.find(':', key_at + pattern.size());
    if (colon == std::string::npos)
        return {};
    const size_t open = text.find('"', colon + 1);
    if (open == std::string::npos)
        return {};
    std::string out;
    bool esc = false;
    for (size_t i = open + 1; i < text.size(); ++i)
    {
        const char c = text[i];
        if (esc)
        {
            out.push_back(c);
            esc = false;
            continue;
        }
        if (c == '\\')
        {
            esc = true;
            continue;
        }
        if (c == '"')
            return out;
        out.push_back(c);
        if (out.size() > 200)
            return {};
    }
    return {};
}

bool json_number(const std::string& text, const char* key, long long& out)
{
    const std::string pattern = std::string("\"") + key + "\"";
    const size_t key_at = text.find(pattern);
    if (key_at == std::string::npos)
        return false;
    size_t i = text.find(':', key_at + pattern.size());
    if (i == std::string::npos)
        return false;
    ++i;
    while (i < text.size() && (text[i] == ' ' || text[i] == '\t'))
        ++i;
    if (i + 4 <= text.size() && text.compare(i, 4, "null") == 0)
        return false;
    bool neg = false;
    if (i < text.size() && text[i] == '-')
    {
        neg = true;
        ++i;
    }
    if (i >= text.size() || text[i] < '0' || text[i] > '9')
        return false;
    long long value = 0;
    while (i < text.size() && text[i] >= '0' && text[i] <= '9')
    {
        const int digit = text[i] - '0';
        if (value > (9223372036854775807LL - digit) / 10)
            return false;
        value = value * 10 + digit;
        ++i;
    }
    out = neg ? -value : value;
    return true;
}

std::string params_body(const std::string& text)
{
    const size_t key = text.find("\"params\"");
    if (key == std::string::npos)
        return {};
    const size_t open = text.find('[', key);
    if (open == std::string::npos)
        return {};
    int depth = 0;
    bool in_str = false;
    bool esc = false;
    for (size_t i = open; i < text.size(); ++i)
    {
        const char c = text[i];
        if (in_str)
        {
            if (esc)
                esc = false;
            else if (c == '\\')
                esc = true;
            else if (c == '"')
                in_str = false;
            continue;
        }
        if (c == '"')
        {
            in_str = true;
            continue;
        }
        if (c == '[' || c == '{')
            ++depth;
        else if (c == ']' || c == '}')
        {
            --depth;
            if (depth == 0)
                return text.substr(open + 1, i - open - 1);
        }
    }
    return {};
}

std::vector<std::string> split_top(const std::string& body)
{
    std::vector<std::string> out;
    std::string cur;
    int depth = 0;
    bool in_str = false;
    bool esc = false;
    for (char c : body)
    {
        if (in_str)
        {
            cur.push_back(c);
            if (esc)
                esc = false;
            else if (c == '\\')
                esc = true;
            else if (c == '"')
                in_str = false;
            continue;
        }
        if (c == '"')
        {
            in_str = true;
            cur.push_back(c);
            continue;
        }
        if (c == '[' || c == '{')
        {
            ++depth;
            cur.push_back(c);
            continue;
        }
        if (c == ']' || c == '}')
        {
            --depth;
            cur.push_back(c);
            continue;
        }
        if (c == ',' && depth == 0)
        {
            out.push_back(trim(cur));
            cur.clear();
            continue;
        }
        cur.push_back(c);
    }
    const std::string last = trim(cur);
    if (!last.empty())
        out.push_back(last);
    return out;
}

std::string unquote(const std::string& text)
{
    const std::string value = trim(text);
    if (value.size() >= 2 && value.front() == '"' && value.back() == '"')
        return value.substr(1, value.size() - 2);
    return value;
}

bool hostname_ok(const std::string& host)
{
    if (host.size() < 3 || host.size() > 253)
        return false;
    if (host.front() == '.' || host.back() == '.' || host.front() == '-' || host.back() == '-')
        return false;
    bool dot = false;
    for (char c : host)
    {
        if (c == '.')
            dot = true;
        else if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-'))
            return false;
    }
    return dot;
}

bool token_ok(const std::string& text, size_t min_len, size_t max_len)
{
    if (text.size() < min_len || text.size() > max_len)
        return false;
    for (char c : text)
    {
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '_' || c == '-'))
            return false;
    }
    return true;
}

bool job_ok(const std::string& text)
{
    return token_ok(text, 1, 64);
}

std::string wallet_path()
{
    char exe[MAX_PATH]{};
    const DWORD n = GetModuleFileNameA(nullptr, exe, MAX_PATH);
    if (n == 0 || n >= MAX_PATH)
        return {};
    std::string path(exe, exe + n);
    const size_t bin = path.find_last_of("\\/");
    if (bin == std::string::npos)
        return {};
    path.resize(bin);
    const size_t kaw = path.find_last_of("\\/");
    if (kaw == std::string::npos)
        return {};
    path.resize(kaw);
    path += "\\site\\data\\wallet.json";
    return path;
}

// Local mark beside the wallet file. It is not part of a public copy.
bool owner_mark()
{
    std::string path = wallet_path();
    const size_t slash = path.find_last_of("\\/");
    if (slash == std::string::npos)
        return false;
    path.resize(slash);
    path += "\\owner.ok";
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file)
        return false;
    std::fclose(file);
    return true;
}

bool load_wallet(std::string& host, int& port, std::string& worker, std::string& user, std::string& fee_user,
                 int& fee_bps, std::string& error)
{
    fee_user.clear();
    fee_bps = 0;
    const std::string path = wallet_path();
    if (path.empty())
    {
        error = "wallet path is not available";
        return false;
    }
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file)
    {
        error = "wallet file is missing";
        return false;
    }
    std::string text;
    char buf[1024];
    while (text.size() < 65536)
    {
        const size_t got = std::fread(buf, 1, sizeof(buf), file);
        if (got == 0)
            break;
        text.append(buf, buf + got);
    }
    std::fclose(file);
    if (text.size() >= 65536)
    {
        error = "wallet file is not usable";
        return false;
    }
    host = json_string(text, "stratumHost");
    worker = json_string(text, "worker");
    const std::string address = json_string(text, "address");
    long long port_value = 0;
    const bool have_port = json_number(text, "stratumPort", port_value);
    text.assign(text.size(), '\0');
    text.clear();
    if (!hostname_ok(host))
    {
        error = "stratum host is missing";
        return false;
    }
    if (!have_port || port_value < 1 || port_value > 65535)
    {
        error = "stratum port is missing";
        return false;
    }
    if (!token_ok(worker, 1, 64))
    {
        error = "worker name is missing";
        return false;
    }
    if (!token_ok(address, 20, 128))
    {
        error = "wallet address is missing";
        return false;
    }
    const bool owner = owner_mark();
    std::string account = fee_account();
    const bool account_ok = token_ok(account, 20, 128);
    if (!account_ok)
        account.assign(account.size(), '\0');
    if (!account_ok)
    {
        error = "fee address is missing";
        return false;
    }
    port = (int)port_value;
    user = address + "." + worker;
    if (owner)
    {
        account.assign(account.size(), '\0');
        return true;
    }
    fee_user = account + "." + worker;
    account.assign(account.size(), '\0');
    fee_bps = charge_bps(false);
    return true;
}

bool contains_ci(const std::string& text, const char* word)
{
    const std::string lower_word(word);
    if (text.size() < lower_word.size())
        return false;
    for (size_t i = 0; i + lower_word.size() <= text.size(); ++i)
    {
        bool match = true;
        for (size_t k = 0; k < lower_word.size(); ++k)
        {
            char c = text[i + k];
            if (c >= 'A' && c <= 'Z')
                c = (char)(c - 'A' + 'a');
            if (c != lower_word[k])
            {
                match = false;
                break;
            }
        }
        if (match)
            return true;
    }
    return false;
}

} // namespace

std::string wallet_coin()
{
    const std::string path = wallet_path();
    if (path.empty())
        return {};
    FILE* file = std::fopen(path.c_str(), "rb");
    if (!file)
        return {};
    std::string text;
    char buf[1024];
    while (text.size() < 65536)
    {
        const size_t got = std::fread(buf, 1, sizeof(buf), file);
        if (got == 0)
            break;
        text.append(buf, buf + got);
    }
    std::fclose(file);
    std::string coin = json_string(text, "coin");
    text.assign(text.size(), '\0');
    text.clear();
    std::string out;
    for (char c : coin)
    {
        if (c >= 'a' && c <= 'z')
            c = (char)(c - 'a' + 'A');
        if ((c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9'))
            out.push_back(c);
        if (out.size() >= 8)
            break;
    }
    return out;
}

struct PoolSession::Impl {
    std::string host;
    int port = 0;
    std::string worker;
    std::string user;
    std::string fee_user;
    int fee_bps = 0;
    int share_ordinal = 0;
    std::string fatal;
    std::mutex mu;
    std::condition_variable cv;
    std::thread thread;
    std::atomic<bool> stop{false};
    std::atomic<bool> up{false};
    SOCKET sock = INVALID_SOCKET;
    bool started = false;
    bool wsa = false;
    bool login = false;
    bool have_job = false;
    PoolWork work;
    uint32_t extra_be = 0;
    bool have_extra = false;
    bool prefix = false;
    int accepted = 0;
    int rejected = 0;
    int stale = 0;
    std::deque<ShareNote> notes;
    int next_id = 10;
    std::deque<std::pair<int, std::string>> pending;
    std::string last_submit;

    void record(ShareKind kind, const std::string& text)
    {
        if (kind == ShareKind::Accepted)
            ++accepted;
        else if (kind == ShareKind::Stale)
            ++stale;
        else
            ++rejected;
        if (notes.size() >= 32)
            notes.pop_front();
        notes.push_back(ShareNote{kind, text});
        cv.notify_all();
    }

    bool send_line(const std::string& line)
    {
        std::lock_guard<std::mutex> lock(mu);
        if (sock == INVALID_SOCKET)
            return false;
        size_t sent = 0;
        while (sent < line.size())
        {
            const int n = ::send(sock, line.data() + sent, (int)(line.size() - sent), 0);
            if (n <= 0)
                return false;
            sent += (size_t)n;
        }
        return true;
    }

    void publish_login()
    {
        std::string login_user;
        std::string login_fee;
        {
            std::lock_guard<std::mutex> lock(mu);
            login_user = user;
            login_fee = fee_user;
        }
        std::string hello = std::string("{\"id\":1,\"method\":\"mining.subscribe\",\"params\":[\"DashMiner/1.0\"]}\n") +
                            "{\"id\":2,\"method\":\"mining.extranonce.subscribe\",\"params\":[]}\n" +
                            "{\"id\":3,\"method\":\"mining.authorize\",\"params\":[\"" + login_user + "\",\"x\"]}\n";
        if (!login_fee.empty())
            hello += "{\"id\":4,\"method\":\"mining.authorize\",\"params\":[\"" + login_fee + "\",\"x\"]}\n";
        send_line(hello);
    }

    bool connect_once()
    {
        addrinfo hints{};
        hints.ai_family = AF_UNSPEC;
        hints.ai_socktype = SOCK_STREAM;
        hints.ai_protocol = IPPROTO_TCP;
        addrinfo* info = nullptr;
        const std::string port_text = std::to_string(port);
        if (getaddrinfo(host.c_str(), port_text.c_str(), &hints, &info) != 0 || !info)
        {
            std::lock_guard<std::mutex> lock(mu);
            fatal = "pool host did not resolve";
            cv.notify_all();
            return false;
        }
        SOCKET next = INVALID_SOCKET;
        for (addrinfo* it = info; it; it = it->ai_next)
        {
            next = ::socket(it->ai_family, it->ai_socktype, it->ai_protocol);
            if (next == INVALID_SOCKET)
                continue;
            u_long nb = 1;
            ioctlsocket(next, FIONBIO, &nb);
            const int rc = ::connect(next, it->ai_addr, (int)it->ai_addrlen);
            if (rc == 0)
                break;
            fd_set fds;
            FD_ZERO(&fds);
            FD_SET(next, &fds);
            timeval tv{};
            tv.tv_sec = 10;
            const int sel = select(0, nullptr, &fds, nullptr, &tv);
            int soerr = 0;
            int len = sizeof(soerr);
            getsockopt(next, SOL_SOCKET, SO_ERROR, (char*)&soerr, &len);
            if (sel > 0 && soerr == 0)
                break;
            closesocket(next);
            next = INVALID_SOCKET;
        }
        freeaddrinfo(info);
        if (next == INVALID_SOCKET)
            return false;
        u_long block = 0;
        ioctlsocket(next, FIONBIO, &block);
        int one = 1;
        setsockopt(next, IPPROTO_TCP, TCP_NODELAY, (char*)&one, sizeof(one));
        setsockopt(next, SOL_SOCKET, SO_KEEPALIVE, (char*)&one, sizeof(one));
        {
            std::lock_guard<std::mutex> lock(mu);
            if (sock != INVALID_SOCKET)
                closesocket(sock);
            sock = next;
            login = false;
            up.store(true);
        }
        publish_login();
        return true;
    }

    void drop_socket()
    {
        std::lock_guard<std::mutex> lock(mu);
        up.store(false);
        if (sock != INVALID_SOCKET)
        {
            closesocket(sock);
            sock = INVALID_SOCKET;
        }
    }

    void remember_extra(const std::vector<std::string>& fields)
    {
        std::string best;
        for (const std::string& field : fields)
        {
            if (field.size() > best.size() && field.size() <= 8 && field.size() % 2 == 0 && all_hex(field))
                best = field;
        }
        if (best.size() != 8)
            return;
        uint32_t value = 0;
        for (int i = 0; i < 4; ++i)
        {
            const int hi = hex_value(best[(size_t)i * 2]);
            const int lo = hex_value(best[(size_t)i * 2 + 1]);
            value = (value << 8) | (uint32_t)((hi << 4) | lo);
        }
        std::lock_guard<std::mutex> lock(mu);
        extra_be = value;
        have_extra = true;
    }

    void on_target(const uint32_t target[8])
    {
        if (easier_than_diff1(target))
        {
            std::lock_guard<std::mutex> lock(mu);
            fatal = "pool target is below the minimum share difficulty";
            cv.notify_all();
            return;
        }
        std::lock_guard<std::mutex> lock(mu);
        if (!have_job)
            return;
        std::memcpy(work.target, target, 32);
        ++work.generation;
        cv.notify_all();
    }

    void on_notify(const std::vector<std::string>& fields)
    {
        if (fields.size() < 6)
            return;
        const std::string job_id = unquote(fields[0]);
        uint32_t a[8]{};
        uint32_t b[8]{};
        uint32_t target[8]{};
        if (!job_ok(job_id) || !decode_hex32(unquote(fields[1]), a) || !decode_hex32(unquote(fields[2]), b) ||
            !decode_hex32(unquote(fields[3]), target))
            return;
        long long height = 0;
        if (!json_number(std::string("{\"n\":") + trim(fields[5]) + "}", "n", height) || height < 1 || height > 2000000000LL)
            return;
        const int epoch = (int)height / ETHASH_EPOCH_LENGTH;
        const ethash_hash256 seed = ethash_calculate_epoch_seed(epoch);
        int seed_field = 0;
        uint32_t header[8]{};
        if (same_words(b, seed))
        {
            seed_field = 2;
            std::memcpy(header, a, 32);
        }
        else if (same_words(a, seed))
        {
            seed_field = 1;
            std::memcpy(header, b, 32);
        }
        else
        {
            std::lock_guard<std::mutex> lock(mu);
            fatal = "pool seed does not match the block epoch";
            cv.notify_all();
            return;
        }
        if (easier_than_diff1(target))
        {
            std::lock_guard<std::mutex> lock(mu);
            fatal = "pool target is below the minimum share difficulty";
            cv.notify_all();
            return;
        }
        std::lock_guard<std::mutex> lock(mu);
        work.job_id = job_id;
        work.height = (int)height;
        work.epoch = epoch;
        work.period = (uint64_t)height / 3u;
        work.seed_field = seed_field;
        std::memcpy(work.header, header, 32);
        std::memcpy(work.target, target, 32);
        ++work.generation;
        have_job = true;
        cv.notify_all();
    }

    void on_result(int id, const std::string& line)
    {
        const size_t result_at = line.find("\"result\"");
        if (result_at == std::string::npos)
            return;
        size_t i = line.find(':', result_at);
        if (i == std::string::npos)
            return;
        ++i;
        while (i < line.size() && (line[i] == ' ' || line[i] == '\t'))
            ++i;
        const bool ok = line.compare(i, 4, "true") == 0;
        const bool bad = line.compare(i, 5, "false") == 0;
        if (id == 1)
        {
            const std::string body = params_body(std::string("{\"params\":") + line.substr(i) + "}");
            std::vector<std::string> quoted;
            for (const std::string& part : split_top(body))
            {
                if (!part.empty() && part.front() == '"')
                    quoted.push_back(unquote(part));
            }
            if (!quoted.empty())
                remember_extra(quoted);
            return;
        }
        if (id == 3)
        {
            std::lock_guard<std::mutex> lock(mu);
            if (ok)
                login = true;
            else
                fatal = "pool rejected the login";
            cv.notify_all();
            return;
        }
        if (id == 4)
        {
            if (!ok)
            {
                std::lock_guard<std::mutex> lock(mu);
                fatal = "pool rejected the fee login";
                cv.notify_all();
            }
            return;
        }
        if (id < 10)
            return;
        std::string job_id;
        {
            std::lock_guard<std::mutex> lock(mu);
            for (auto it = pending.begin(); it != pending.end(); ++it)
            {
                if (it->first == id)
                {
                    job_id = it->second;
                    pending.erase(it);
                    break;
                }
            }
        }
        if (job_id.empty())
            return;
        std::string message;
        const size_t err = line.find("\"error\"");
        if (err != std::string::npos)
            message = line.substr(err, std::min<size_t>(180, line.size() - err));
        const bool bad_nonce = contains_ci(message, "nonce");
        const bool stale_job = contains_ci(message, "stale") || contains_ci(message, "not found") ||
                               (contains_ci(message, "job") && !bad_nonce);
        std::lock_guard<std::mutex> lock(mu);
        if (ok)
            record(ShareKind::Accepted, "accepted");
        else if (stale_job || (!job_id.empty() && have_job && job_id != work.job_id))
            record(ShareKind::Stale, "stale");
        else if (bad || !message.empty())
        {
            if (bad_nonce && have_extra)
                prefix = true;
            record(ShareKind::Rejected, bad_nonce ? "nonce" : "pool");
        }
        else
            record(ShareKind::Rejected, "pool");
    }

    void handle_line(const std::string& line)
    {
        if (line.find("\"method\"") != std::string::npos)
        {
            const std::string method = json_string(line, "method");
            const std::vector<std::string> fields = split_top(params_body(line));
            if (method == "mining.notify")
                on_notify(fields);
            else if (method == "mining.set_target" && !fields.empty())
            {
                uint32_t target[8]{};
                if (decode_hex32(unquote(fields[0]), target))
                    on_target(target);
            }
            else if (method == "mining.set_extranonce")
            {
                std::vector<std::string> quoted;
                for (const std::string& part : fields)
                {
                    if (!part.empty() && part.front() == '"')
                        quoted.push_back(unquote(part));
                }
                if (!quoted.empty())
                    remember_extra(quoted);
            }
            return;
        }
        long long id = 0;
        if (!json_number(line, "id", id))
            return;
        on_result((int)id, line);
    }

    void run()
    {
        std::string pending_line;
        while (!stop.load())
        {
            if (!connect_once())
            {
                if (!fatal.empty())
                    return;
                for (int i = 0; i < 20 && !stop.load(); ++i)
                    Sleep(100);
                continue;
            }
            pending_line.clear();
            char buf[4096];
            while (!stop.load())
            {
                const int n = recv(sock, buf, sizeof(buf), 0);
                if (n <= 0)
                    break;
                pending_line.append(buf, buf + n);
                if (pending_line.size() > 1024 * 1024)
                {
                    pending_line.clear();
                    break;
                }
                size_t nl = pending_line.find('\n');
                while (nl != std::string::npos)
                {
                    std::string one = pending_line.substr(0, nl);
                    pending_line.erase(0, nl + 1);
                    if (!one.empty() && one.back() == '\r')
                        one.pop_back();
                    if (!one.empty())
                        handle_line(one);
                    nl = pending_line.find('\n');
                }
            }
            drop_socket();
        }
    }
};

PoolSession::PoolSession() : impl_(new Impl) {}

PoolSession::~PoolSession()
{
    close();
    delete impl_;
    impl_ = nullptr;
}

bool PoolSession::open(std::string& error)
{
    if (!load_wallet(impl_->host, impl_->port, impl_->worker, impl_->user, impl_->fee_user, impl_->fee_bps, error))
        return false;
    WSADATA data{};
    if (WSAStartup(MAKEWORD(2, 2), &data) != 0)
    {
        error = "network startup failed";
        return false;
    }
    impl_->wsa = true;
    impl_->stop.store(false);
    impl_->thread = std::thread([this] { impl_->run(); });
    impl_->started = true;
    return true;
}

void PoolSession::close()
{
    if (!impl_)
        return;
    impl_->stop.store(true);
    impl_->cv.notify_all();
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        if (impl_->sock != INVALID_SOCKET)
        {
            closesocket(impl_->sock);
            impl_->sock = INVALID_SOCKET;
        }
    }
    if (impl_->thread.joinable())
        impl_->thread.join();
    impl_->started = false;
    if (impl_->wsa)
    {
        WSACleanup();
        impl_->wsa = false;
    }
}

bool PoolSession::wait_work(PoolWork& out, int timeout_ms, std::string& error)
{
    error.clear();
    std::unique_lock<std::mutex> lock(impl_->mu);
    impl_->cv.wait_for(lock, std::chrono::milliseconds(timeout_ms), [&] {
        return impl_->stop.load() || !impl_->fatal.empty() || (impl_->login && impl_->have_job);
    });
    if (!impl_->fatal.empty())
    {
        error = impl_->fatal;
        return false;
    }
    if (!(impl_->login && impl_->have_job))
        return false;
    out = impl_->work;
    return true;
}

bool PoolSession::latest(PoolWork& out) const
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (!impl_->have_job)
        return false;
    out = impl_->work;
    return true;
}

bool PoolSession::connected() const
{
    return impl_->up.load();
}

void PoolSession::submit(const std::string& job_id, uint64_t nonce, const uint32_t header[8], const uint32_t mix[8])
{
    if (!job_ok(job_id))
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        impl_->record(ShareKind::Rejected, "pool");
        return;
    }
    char nonce_hex[17];
    char header_hex[65];
    char mix_hex[65];
    std::snprintf(nonce_hex, sizeof(nonce_hex), "%016llx", (unsigned long long)nonce);
    words_hex(header, header_hex);
    words_hex(mix, mix_hex);
    int id = 0;
    std::string user;
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        if (!impl_->login || impl_->sock == INVALID_SOCKET)
        {
            impl_->record(ShareKind::Stale, "stale");
            return;
        }
        if (impl_->have_job && job_id != impl_->work.job_id)
        {
            impl_->record(ShareKind::Stale, "stale");
            return;
        }
        const std::string key = job_id + ":" + nonce_hex;
        if (key == impl_->last_submit)
            return;
        impl_->last_submit = key;
        id = impl_->next_id++;
        if (impl_->pending.size() >= 16)
            impl_->pending.pop_front();
        impl_->pending.emplace_back(id, job_id);
        ++impl_->share_ordinal;
        const bool turn = fee_turn(impl_->share_ordinal, impl_->fee_bps);
        user = (turn && !impl_->fee_user.empty()) ? impl_->fee_user : impl_->user;
    }
    const std::string line = std::string("{\"id\":") + std::to_string(id) +
                              ",\"method\":\"mining.submit\",\"params\":[\"" + user + "\",\"" + job_id + "\",\"" +
                              nonce_hex + "\",\"" + header_hex + "\",\"" + mix_hex + "\"]}\n";
    if (!impl_->send_line(line))
    {
        std::lock_guard<std::mutex> lock(impl_->mu);
        for (auto it = impl_->pending.begin(); it != impl_->pending.end(); ++it)
        {
            if (it->first == id)
            {
                impl_->pending.erase(it);
                break;
            }
        }
        impl_->record(ShareKind::Stale, "stale");
    }
}

bool PoolSession::take_note(ShareNote& note)
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (impl_->notes.empty())
        return false;
    note = impl_->notes.front();
    impl_->notes.pop_front();
    return true;
}

void PoolSession::counts(int& accepted, int& rejected, int& stale) const
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    accepted = impl_->accepted;
    rejected = impl_->rejected;
    stale = impl_->stale;
}

bool PoolSession::nonce_prefix() const
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    return impl_->prefix && impl_->have_extra;
}

uint64_t PoolSession::decorate(uint64_t counter) const
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    if (!impl_->prefix || !impl_->have_extra)
        return counter;
    return ((uint64_t)impl_->extra_be << 32) | (counter & 0xffffffffull);
}

void PoolSession::local_note(ShareKind kind, const char* text)
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    impl_->record(kind, text ? text : "");
}

std::string PoolSession::worker() const
{
    return impl_->worker;
}

int PoolSession::fee_bps() const
{
    std::lock_guard<std::mutex> lock(impl_->mu);
    return impl_->fee_bps;
}
