// Behavioral RAM/UART around GHDL-synthesized original VHDL RTL. No CPU emulation.
// Default top: rv32_native_soc (native buses). With -DAXI_SOC: rv32_axi_soc, whose
// AXI4-Lite master is served by the interconnect model below, and whose Ethernet
// MAC talks MII to the PHY/network-peer model (--net).
#ifdef AXI_SOC
#include "Vrv32_axi_soc.h"
typedef Vrv32_axi_soc Top;
#define BUS_TAG " via arbiter/AXI4-Lite bridge/AXI CLINT+PLIC"
#else
#include "Vrv32_native_soc.h"
typedef Vrv32_native_soc Top;
#define BUS_TAG ""
#endif
#include "verilated.h"
#include <cstdint>
#include <fstream>
#include <iostream>
#include <vector>
#include <array>
#include <stdexcept>
#include <string>
#include <cstring>
#include <cstdlib>
#include <deque>
static std::vector<uint32_t> ram(0x08000000/4,0);
static std::array<uint32_t,2048> rom{};
static std::array<uint32_t,8> uart{};
static std::ofstream console("console.log");
static bool done=false;
static uint32_t result=0;
static std::string uart_line;
static std::deque<uint8_t> rx;
static bool shell_mode=false,net_mode=false,user_ready=false,commands_queued=false;
static void type(const std::string &text) {for(char ch:text) rx.push_back(ch);}
static void net_console_line(const std::string &line);
static uint8_t dll=0,dlm=0,fcr=0;
static uint32_t iir() {
  uint32_t v=1;
  if((uart[1]&1) && !rx.empty()) v=4;
  else if(uart[1]&2) v=2;
  return v | ((fcr&1)?0xc0:0);
}
static bool uart_irq() {return (uart[4]&8) && (iir()&1)==0;}
static uint32_t read_word(uint32_t a) {
  if(a>=0x08000000 && a<0x10000000) return ram[(a-0x08000000)/4];
  if(a>=0x10000 && a<0x12000) return rom[(a-0x10000)/4];
  if(a>=0x10001000 && a<0x10001020) {
    unsigned r=(a-0x10001000)/4;
    if(r==0) return (uart[3]&0x80)?dll:(rx.empty()?0:rx.front());
    if(r==1 && (uart[3]&0x80)) return dlm;
    if(r==5) return 0x60 | (rx.empty()?0:1);
    if(r==2) return iir();
    if(r==6 && (uart[4]&16)) return ((uart[4]&2)?0x10:0)|((uart[4]&1)?0x20:0)|((uart[4]&4)?0x40:0)|((uart[4]&8)?0x80:0);
    return uart[r];
  }
  if(a==0x03000000) return 0;
  throw std::runtime_error("unmapped read address "+std::to_string(a));
}
static void write_word(uint32_t a,uint32_t d,unsigned mask) {
  if(a>=0x08000000 && a<0x10000000) {
    uint32_t &v=ram[(a-0x08000000)/4];
    for(unsigned b=0;b<4;b++) if(mask&(1<<b)) v=(v&~(0xffu<<(8*b)))|(d&(0xffu<<(8*b)));
  } else if(a>=0x10001000 && a<0x10001020) {
    unsigned r=(a-0x10001000)/4;
    if(r==0 && (uart[3]&0x80)) {dll=d;return;}
    if(r==1 && (uart[3]&0x80)) {dlm=d;return;}
    if(r==1) uart[r]=d&15;
    else if(r==2) {fcr=d&0xc9;if(d&2) rx.clear();return;}
    else if(r==4) uart[r]=d&31;
    else if(r!=5 && r!=6) uart[r]=d&255;
    if(r==0 && !(uart[3]&0x80)) {
      if(uart[4]&16) {if(rx.size()<16) rx.push_back(d&255);return;}
      char c=d&255;console.put(c);std::cout.put(c);
      if(c=='\n') {
        console.flush();std::cout.flush();
        if(uart_line.find("Kernel panic")!=std::string::npos) {done=true;result=0xdead;}
        if(uart_line.find("RV32_LINUX_USERSPACE_READY")!=std::string::npos) user_ready=true;
        if(shell_mode && !net_mode && uart_line=="RV32_SHELL_OK") {done=true;result=1;}
        if(net_mode) net_console_line(uart_line);
        uart_line.clear();
      } else if(c!='\r') uart_line+=c;
      if(shell_mode && user_ready && !commands_queued && uart_line.size()>=2 && uart_line.substr(uart_line.size()-2)=="# ") {
        if(net_mode) type("echo RV32_SHELL_OK\nifconfig eth0 10.0.0.2 netmask 255.255.255.0 up\n"
          "ping -c 3 -i 0.2 10.0.0.1\nping -c 2 -i 0.2 -s 1400 10.0.0.1\necho RV32_LINUX_PINGS_DONE\n");
        else type("echo RV32_SHELL_OK\nuname -a\ncat /proc/cpuinfo\n");
        commands_queued=true;
      }
    }
  } else if(a==0x03000000) {done=true;result=d;}
  else throw std::runtime_error("unmapped write address "+std::to_string(a));
}
static void load(const char *path,uint32_t addr) {
  std::ifstream f(path,std::ios::binary);if(!f) throw std::runtime_error(std::string("cannot load ")+path);
  std::vector<char> bytes((std::istreambuf_iterator<char>(f)),{});
  if(addr==0x10000) {if(bytes.size()>sizeof(rom)) throw std::runtime_error("ROM overflow");std::memcpy(rom.data(),bytes.data(),bytes.size());}
  else {if(uint64_t(addr-0x08000000)+bytes.size()>0x08000000) throw std::runtime_error("RAM overflow");std::memcpy(reinterpret_cast<char*>(ram.data())+addr-0x08000000,bytes.data(),bytes.size());}
}
#ifdef AXI_SOC
// Single-master AXI4-Lite interconnect matching the block-design address map.
// Boot BRAM, DDR and UART are modeled here; CLINT/PLIC transactions are
// forwarded to the RTL AXI slaves. Unmapped addresses return DECERR. Every
// transaction pays RV32_XBAR_LAT cycles, DDR additionally RV32_DDR_LAT.
enum Target {BOOT_RAM,DDR,UART,CLINT,PLIC,ETH,TEST,UNMAPPED};
static bool forwarded(Target t) {return t==CLINT || t==PLIC || t==ETH;}
static Target decode(uint32_t a) {
  if(a>=0x10000 && a<0x14000) return BOOT_RAM;
  if(a>=0x08000000 && a<0x10000000) return DDR;
  if(a>=0x10000000 && a<0x10010000) return UART;
  if(a>=0x10020000 && a<0x10030000) return ETH;
  if(a>=0x02000000 && a<0x02010000) return CLINT;
  if(a>=0x40000000 && a<0x44000000) return PLIC;
  if(a==0x03000000) return TEST; // harness pass/fail register for the SBI payload test
  return UNMAPPED;
}
static unsigned xbar_latency=2,ddr_latency=10;
static unsigned latency(Target t) {return xbar_latency+(t==DDR?ddr_latency:0);}
static uint32_t model_read(uint32_t a) {
  if(a>=0x10000000 && a<0x10010000 && !(a>=0x10001000 && a<0x10001020)) return 0;
  uint32_t v=read_word(a);
  if(a==0x10001000 && !(uart[3]&0x80) && !rx.empty()) rx.pop_front();
  return v;
}
static void model_write(uint32_t a,uint32_t d,unsigned strobe) {
  if(a>=0x10000 && a<0x14000) {
    uint32_t &v=rom[(a-0x10000)/4];
    for(unsigned b=0;b<4;b++) if(strobe&(1<<b)) v=(v&~(0xffu<<(8*b)))|(d&(0xffu<<(8*b)));
  } else if(a>=0x10000000 && a<0x10010000 && !(a>=0x10001000 && a<0x10001020)) {}
  else write_word(a,d,strobe);
}
struct Interconnect {
  int rs=0,ws=0;unsigned rwait=0,wwait=0;Target rt=UNMAPPED,wt=UNMAPPED;
  uint32_t raddr=0,rdata=0,waddr=0,wdata=0;unsigned wstrb=0,rresp=0,bresp=0;
  unsigned rlen=0,rbeat=0; // AXI4 INCR read bursts (cache line fills)
  std::vector<std::pair<uint32_t,unsigned>> wbeats; // write burst data (write combining)
  bool aw_got=false,w_got=false,saw_done=false,sw_done=false;
  uint64_t reads=0,writes=0;
  // Drive harness-owned inputs from registered state only (Moore outputs).
  void drive(Top &t) {
    t.m_arready=rs==0;t.m_rvalid=rs==4;t.m_rdata=rdata;t.m_rresp=rresp;t.m_rlast=rbeat==rlen;
    t.m_awready=ws==0 && !aw_got;t.m_wready=ws==0 && !w_got;t.m_bvalid=ws==4;t.m_bresp=bresp;
#define SLAVE_DRIVE(p,T) t.p##_arvalid=rs==1 && rt==T;t.p##_araddr=raddr;t.p##_rready=rs==2 && rt==T; \
    t.p##_awvalid=ws==1 && wt==T && !saw_done;t.p##_wvalid=ws==1 && wt==T && !sw_done; \
    t.p##_awaddr=waddr;t.p##_wdata=wdata;t.p##_wstrb=wstrb;t.p##_bready=ws==2 && wt==T;
    SLAVE_DRIVE(clint,CLINT) SLAVE_DRIVE(plic,PLIC) SLAVE_DRIVE(eth,ETH)
  }
  // Sample handshakes before the edge, then advance state after it.
  struct Hs {bool ar,r,aw,w,b,sar,sr,saw,sw,sb,wlast;uint32_t araddr,awaddr,wd,sdata;unsigned ws,sresp,arlen,awlen;};
  Hs sample(Top &t) {
    Hs h{};
    h.ar=t.m_arvalid && t.m_arready;h.r=t.m_rvalid && t.m_rready;
    h.aw=t.m_awvalid && t.m_awready;h.w=t.m_wvalid && t.m_wready;h.b=t.m_bvalid && t.m_bready;
    h.araddr=t.m_araddr;h.awaddr=t.m_awaddr;h.wd=t.m_wdata;h.ws=t.m_wstrb;h.arlen=t.m_arlen;h.awlen=t.m_awlen;h.wlast=t.m_wlast;
    unsigned rr=0,br=0;
#define SLAVE_READ(p) h.sar=t.p##_arvalid && t.p##_arready;h.sr=t.p##_rvalid && t.p##_rready;h.sdata=t.p##_rdata;rr=t.p##_rresp;
#define SLAVE_WRITE(p) h.saw=t.p##_awvalid && t.p##_awready;h.sw=t.p##_wvalid && t.p##_wready;h.sb=t.p##_bvalid && t.p##_bready;br=t.p##_bresp;
    switch(rt) {case CLINT:SLAVE_READ(clint) break;case PLIC:SLAVE_READ(plic) break;case ETH:SLAVE_READ(eth) break;default:break;}
    switch(wt) {case CLINT:SLAVE_WRITE(clint) break;case PLIC:SLAVE_WRITE(plic) break;case ETH:SLAVE_WRITE(eth) break;default:break;}
    h.sresp=h.sr?rr:br;
    return h;
  }
  void advance(const Hs &h) {
    switch(rs) {
      case 0: if(h.ar) {raddr=h.araddr;rt=decode(raddr);reads++;rlen=h.arlen;rbeat=0;
        if(rlen && (forwarded(rt) || (raddr&(4*(rlen+1)-1))))
          throw std::runtime_error("burst read to a forwarded slave or unaligned line");
        if(forwarded(rt)) rs=1;else {rwait=latency(rt);rs=3;}} break;
      case 1: if(h.sar) rs=2; break;
      case 2: if(h.sr) {rdata=h.sdata;rresp=h.sresp;rwait=latency(rt);rs=3;} break;
      case 3: if(rwait) rwait--;
        else {
          if(rt==UNMAPPED) {rdata=0;rresp=3;}
          else if(!forwarded(rt)) {rdata=rt==TEST?0:model_read(raddr+4*rbeat);rresp=0;}
          rs=4;
        } break;
      case 4: if(h.r) {
        // Burst beats follow back to back after the first word's latency.
        if(rbeat<rlen) {rbeat++;rwait=0;rs=3;} else {rs=0;rbeat=rlen=0;}
      } break;
    }
    switch(ws) {
      case 0:
        if(h.aw) {waddr=h.awaddr;aw_got=true;}
        if(h.w) {wbeats.push_back({h.wd,h.ws});wdata=wbeats[0].first;wstrb=wbeats[0].second;if(h.wlast) w_got=true;}
        if(aw_got && w_got) {wt=decode(waddr);writes++;saw_done=sw_done=false;
          if(forwarded(wt)) ws=1;else {wwait=latency(wt);ws=3;}}
        break;
      case 1: if(h.saw) saw_done=true;if(h.sw) sw_done=true;if(saw_done && sw_done) ws=2; break;
      case 2: if(h.sb) {bresp=h.sresp;wwait=latency(wt);ws=3;} break;
      case 3: if(wwait) wwait--;
        else {
          if(wt==UNMAPPED) bresp=3;
          else if(!forwarded(wt)) {
            for(size_t i=0;i<wbeats.size();i++) model_write(waddr+4*i,wbeats[i].first,wbeats[i].second);
            bresp=0;
          }
          ws=4;
        } break;
      case 4: if(h.b) {ws=0;aw_got=w_got=false;wbeats.clear();} break;
    }
  }
};
#endif
// MII PHY plus a minimal IPv4 host (10.0.0.1): answers ARP and ICMP echo,
// pings Linux (10.0.0.2) on request, and checks every frame's preamble, SFD
// and FCS. Both MII clocks run at half the system clock (25 MHz at 50 MHz).
typedef std::vector<uint8_t> Bytes;
static uint32_t crc32(const uint8_t *p,size_t n) {
  uint32_t c=0xffffffff;
  for(size_t i=0;i<n;i++) {c^=p[i];for(int b=0;b<8;b++) c=(c>>1)^(0xedb88320&-(c&1));}
  return ~c;
}
static uint16_t checksum(const uint8_t *p,size_t n) {
  uint32_t s=0;for(size_t i=0;i+1<n;i+=2) s+=(p[i]<<8)|p[i+1];
  if(n&1) s+=p[n-1]<<8;while(s>>16) s=(s&0xffff)+(s>>16);return ~s&0xffff;
}
struct NetPeer {
  const uint8_t mac[6]={2,0,0,0,0,1};const uint8_t ip[4]={10,0,0,1},linux_ip[4]={10,0,0,2};
  uint8_t linux_mac[6]={};bool linux_mac_known=false;
  std::deque<Bytes> tx_queue;std::vector<uint8_t> nibbles;bool in_frame=false;
  Bytes wire;size_t wire_pos=0;unsigned gap=0;
  uint64_t frames_in=0,frames_out=0,bad_frames=0,arp_replies=0,echo_answered=0,echo_answered_large=0,replies_from_linux=0;
  unsigned pings_sent=0,pings_wanted=0;uint64_t next_ping_tick=0;uint16_t seq=0;
  void put16(Bytes &f,size_t o,unsigned v) {f[o]=v>>8;f[o+1]=v&255;}
  Bytes ether(const uint8_t *dst,unsigned type,size_t payload) {
    Bytes f(14+payload,0);std::memcpy(&f[0],dst,6);std::memcpy(&f[6],mac,6);put16(f,12,type);return f;
  }
  void send(const Bytes &f) {tx_queue.push_back(f);}
  void ipv4(Bytes &f,unsigned proto,size_t length) { // header at 14, fills checksum
    uint8_t *h=&f[14];h[0]=0x45;h[1]=0;h[2]=length>>8;h[3]=length&255;h[4]=0;h[5]=0;h[6]=0x40;h[7]=0;
    h[8]=64;h[9]=proto;h[10]=h[11]=0;std::memcpy(h+12,ip,4);std::memcpy(h+16,linux_ip,4);
    unsigned c=checksum(h,20);h[10]=c>>8;h[11]=c&255;
  }
  void ping_linux() {
    if(!linux_mac_known) throw std::runtime_error("peer ping before Linux MAC is known");
    Bytes f=ether(linux_mac,0x0800,20+8+56);ipv4(f,1,20+8+56);
    uint8_t *m=&f[34];m[0]=8;m[1]=0;m[4]=0x12;m[5]=0x34;m[6]=seq>>8;m[7]=seq&255;seq++;
    for(int i=0;i<56;i++) m[8+i]=i;
    unsigned c=checksum(m,64);m[2]=c>>8;m[3]=c&255;send(f);pings_sent++;
    std::cerr<<"NET peer -> echo request seq="<<seq-1<<"\n";
  }
  void receive(const Bytes &f) {
    if(f.size()<14) {bad_frames++;return;}
    unsigned type=(f[12]<<8)|f[13];
    if(type==0x0806 && f.size()>=42) {
      const uint8_t *a=&f[14];unsigned op=(a[6]<<8)|a[7];
      std::memcpy(linux_mac,a+8,6);linux_mac_known=true;
      if(op==1 && std::memcmp(a+24,ip,4)==0) {
        Bytes r=ether(a+8,0x0806,28);uint8_t *b=&r[14];
        b[1]=1;b[2]=8;b[4]=6;b[5]=4;b[7]=2;std::memcpy(b+8,mac,6);std::memcpy(b+14,ip,4);
        std::memcpy(b+18,a+8,6);std::memcpy(b+24,a+14,4);send(r);arp_replies++;
        std::cerr<<"NET peer <- ARP who-has 10.0.0.1, replied\n";
      }
      return;
    }
    if(type!=0x0800 || f.size()<34) return;
    const uint8_t *h=&f[14];size_t ihl=(h[0]&15)*4,total=(h[2]<<8)|h[3];
    if((h[0]>>4)!=4 || checksum(h,ihl)!=0 || 14+total>f.size()) {bad_frames++;std::cerr<<"NET bad IPv4 header\n";return;}
    if(h[9]!=1 || std::memcmp(h+16,ip,4)!=0) return;
    const uint8_t *m=h+ihl;size_t mlen=total-ihl;
    if(checksum(m,mlen)!=0) {bad_frames++;std::cerr<<"NET bad ICMP checksum\n";return;}
    if(m[0]==8) {
      Bytes r=ether(&f[6],0x0800,total);std::memcpy(&r[14],h,total);
      std::memcpy(&r[14+12],ip,4);std::memcpy(&r[14+16],h+12,4);
      r[14+10]=r[14+11]=0;unsigned c=checksum(&r[14],ihl);r[14+10]=c>>8;r[14+11]=c&255;
      uint8_t *e=&r[14+ihl];e[0]=0;e[2]=e[3]=0;c=checksum(e,mlen);e[2]=c>>8;e[3]=c&255;send(r);
      echo_answered++;if(total>1000) echo_answered_large++;
      std::cerr<<"NET peer <- echo request len="<<total<<", replied\n";
    } else if(m[0]==0) {replies_from_linux++;std::cerr<<"NET peer <- echo reply from Linux\n";}
  }
  // Called at each MII rising edge with the MAC's TX outputs from the previous edge.
  void sample_tx(bool en,unsigned d) {
    if(en) {nibbles.push_back(d&15);in_frame=true;return;}
    if(!in_frame) return;
    in_frame=false;frames_out++;
    Bytes b;for(size_t i=0;i+1<nibbles.size();i+=2) b.push_back(nibbles[i]|(nibbles[i+1]<<4));
    bool ok=nibbles.size()%2==0 && b.size()>=8+64;
    for(int i=0;ok && i<7;i++) ok=b[i]==0x55;
    ok=ok && b[7]==0xd5;
    if(ok) {
      uint32_t fcs=b[b.size()-4]|(b[b.size()-3]<<8)|(b[b.size()-2]<<16)|(uint32_t(b[b.size()-1])<<24);
      ok=crc32(&b[8],b.size()-12)==fcs;
    }
    nibbles.clear();
    if(!ok) {bad_frames++;std::cerr<<"NET malformed frame from MAC\n";return;}
    receive(Bytes(b.begin()+8,b.end()-4));
  }
  // Called at each MII falling edge: next RX nibble for the MAC.
  void drive_rx(bool &dv,unsigned &d) {
    if(wire_pos<wire.size()*2) {
      uint8_t byte=wire[wire_pos/2];d=(wire_pos&1)?byte>>4:byte&15;dv=true;wire_pos++;return;
    }
    dv=false;d=0;
    if(gap) {gap--;return;}
    if(tx_queue.empty()) return;
    Bytes f=tx_queue.front();tx_queue.pop_front();frames_in++;
    if(f.size()<60) f.resize(60,0);
    uint32_t fcs=crc32(f.data(),f.size());
    wire.assign(7,0x55);wire.push_back(0xd5);wire.insert(wire.end(),f.begin(),f.end());
    for(int i=0;i<4;i++) wire.push_back(fcs>>(8*i));
    wire_pos=0;gap=24;
  }
};
static NetPeer net;
static uint64_t now_tick=0;
static std::vector<std::string> ping_summaries;
static bool linux_pings_done=false,stats_queued=false;
// A marker printed by `echo`, possibly right after a shell prompt, but not the
// echoed command line itself.
static bool marker(const std::string &line,const std::string &m) {
  return line.size()>=m.size() && line.compare(line.size()-m.size(),m.size(),m)==0 && line.find("echo")==std::string::npos;
}
static void net_console_line(const std::string &line) {
  if(line.find("packets transmitted")!=std::string::npos) ping_summaries.push_back(line);
  if(marker(line,"RV32_LINUX_PINGS_DONE") && !linux_pings_done) {linux_pings_done=true;net.pings_wanted=3;net.next_ping_tick=now_tick;}
  if(marker(line,"RV32_NET_DONE")) {
    bool ok=ping_summaries.size()==2 && ping_summaries[0].find("3 packets transmitted, 3 packets received")!=std::string::npos &&
      ping_summaries[1].find("2 packets transmitted, 2 packets received")!=std::string::npos &&
      net.echo_answered==5 && net.echo_answered_large==2 && net.replies_from_linux==3 && net.bad_frames==0;
    done=true;result=ok?1:0xbad;
  }
}
// Peer pings Linux once its own pings are finished, one at a time.
static void net_tick() {
  if(net.pings_sent<net.pings_wanted && net.replies_from_linux==net.pings_sent && now_tick>=net.next_ping_tick) {
    net.ping_linux();net.next_ping_tick=now_tick+200000;
  }
  if(linux_pings_done && !stats_queued && net.replies_from_linux==3) {
    type("cat /proc/net/dev\nifconfig eth0\necho RV32_NET_DONE\n");stats_queued=true;
  }
}
// MII clocks toggle with the falling system edge (rise on odd ticks): sample
// the MAC's TX outputs before a rising edge, present RX nibbles at a falling one.
static bool mii_dv=false;static unsigned mii_d=0;
static void mii_step(Top &top,uint64_t tick) {
  now_tick=tick;
  bool rise=tick&1;
  if(rise) net.sample_tx(top.mii_tx_en,top.mii_txd);else net.drive_rx(mii_dv,mii_d);
  top.mii_rx_clk=rise;top.mii_tx_clk=rise;top.mii_rx_dv=mii_dv;top.mii_rxd=mii_d;
  if(net_mode && top.resetn) net_tick();
}
int main(int argc,char **argv) {
  Verilated::commandArgs(argc,argv);Top top;
  std::array<uint32_t,64> pcs{},insns{};uint64_t retires=0;
  try {
    net_mode=argc>1 && std::string(argv[1])=="--net";
    shell_mode=net_mode || (argc>1 && std::string(argv[1])=="--shell");
    bool kernel_mode=shell_mode || (argc>1 && std::string(argv[1])=="--kernel");
    load("reset.bin",0x10000);load("fw_jump.bin",0x08000000);load(kernel_mode?"Image":"payload.bin",0x08400000);load(shell_mode?"rv32-zynq-initrd.dtb":"rv32-zynq.dtb",0x0e000000);
    if(shell_mode) load("initramfs.cpio",0x0d000000);
    uint64_t limit=shell_mode?3000000000ull:(kernel_mode?200000000:100000000);
    if(const char *env=std::getenv("RV32_CYCLE_LIMIT")) limit=std::strtoull(env,nullptr,0);
#ifdef AXI_SOC
    if(const char *env=std::getenv("RV32_XBAR_LAT")) xbar_latency=std::strtoul(env,nullptr,0);
    if(const char *env=std::getenv("RV32_DDR_LAT")) ddr_latency=std::strtoul(env,nullptr,0);
    std::cerr<<"AXI_MODEL xbar_latency="<<xbar_latency<<" ddr_latency="<<ddr_latency<<"\n";
    Interconnect bus;
    for(uint64_t tick=0;tick<limit && !done;tick++) {
      mii_step(top,tick);
      top.clk=0;top.resetn=tick>=20;top.irq_sources=(uart_irq()?1:0)|(top.eth_irq?2:0);
      bus.drive(top);top.eval();
      Interconnect::Hs hs=bus.sample(top);
      if(top.resetn && top.retire_valid) {pcs[retires%64]=top.retire_pc;insns[retires%64]=top.retire_insn;retires++;}
      top.clk=1;top.eval();
      if(top.resetn) bus.advance(hs);
      if(tick%1000000==0) std::cerr<<"BOOT_PROGRESS cycles="<<tick<<" retires="<<retires<<" PC="<<std::hex<<top.retire_pc<<" fault="<<top.fault_pc<<" cause="<<top.fault_cause<<std::dec<<" axi_reads="<<bus.reads<<" axi_writes="<<bus.writes<<"\n";
    }
#else
    for(uint64_t tick=0;tick<limit && !done;tick++) {
      mii_step(top,tick);
      top.clk=0;top.resetn=tick>=20;top.irq_sources=(uart_irq()?1:0)|(top.eth_irq?2:0);
      top.i_ready=0;top.d_ready=0;top.i_error=0;top.d_error=0;top.eval();
      if(top.i_valid) {top.i_rdata=read_word(top.i_addr);top.i_ready=1;}
      if(top.d_valid) {top.d_rdata=read_word(top.d_addr);top.d_ready=1;}
      top.eval();
      bool store=top.resetn && top.d_valid && top.d_ready && top.d_write;
      bool rx_read=top.resetn && top.d_valid && top.d_ready && !top.d_write && top.d_addr==0x10001000 && !(uart[3]&0x80);
      uint32_t a=top.d_addr,d=top.d_wdata;unsigned st=top.d_wstrb;
      if(top.resetn && top.retire_valid) {pcs[retires%64]=top.retire_pc;insns[retires%64]=top.retire_insn;retires++;}
      top.clk=1;top.eval();if(store) write_word(a,d,st);if(rx_read && !rx.empty()) rx.pop_front();
      if(tick%1000000==0) std::cerr<<"BOOT_PROGRESS cycles="<<tick<<" retires="<<retires<<" PC="<<std::hex<<top.retire_pc<<" fault="<<top.fault_pc<<" cause="<<top.fault_cause<<std::dec<<"\n";
    }
#endif
    if(!done || result!=1) throw std::runtime_error(done?"payload failure":"cycle limit exceeded");
    if(net_mode) std::cout<<"\nLINUX_NET_PASS eth0 via liteeth driver on VHDL MII MAC: Linux pinged peer 3x64B+2x1400B, peer pinged Linux 3x"
      <<" frames_from_mac="<<net.frames_out<<" frames_to_mac="<<net.frames_in<<" arp_replies="<<net.arp_replies<<BUS_TAG<<" retires="<<retires<<"\n";
    else if(shell_mode) std::cout<<"\nLINUX_SHELL_PASS BusyBox shell executed echo through UART receive/interrupt path"<<BUS_TAG<<" retires="<<retires<<"\n";
    else std::cout<<"\nBOOT_PASS original VHDL CPU/cache/CLINT/PLIC -> OpenSBI -> checked supervisor payload"<<BUS_TAG<<" retires="<<retires<<"\n";
    return 0;
  } catch(const std::exception &e) {
    std::cerr<<"BOOT_FAIL "<<e.what()<<" fault="<<std::hex<<top.fault_pc<<" cause="<<top.fault_cause<<"\n";
    for(unsigned n=0;n<64 && n<retires;n++){unsigned k=(retires-std::min<uint64_t>(64,retires)+n)%64;std::cerr<<pcs[k]<<" "<<insns[k]<<"\n";}
    return 1;
  }
}
