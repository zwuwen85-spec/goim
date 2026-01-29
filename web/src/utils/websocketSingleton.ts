import { ref, computed } from 'vue'
import { encodeMessage, decodeMessage, OP_HEARTBEAT, OP_AUTH, OP_CHANGE_ROOM, OP_CHANGE_ROOM_REPLY, getOpName, PROTOCOL_VERSION } from './protocol'

export type WebSocketStatus = 'connecting' | 'connected' | 'disconnected' | 'error'

export interface Message {
  msg_id: string
  from_user_id: number
  conversation_id: number
  conversation_type: number
  msg_type: number
  content: string
  seq: number
  created_at: number
}

export interface GroupUpdateMessage {
  type: 'group_update'
  group_id: number
  group_no?: string
  name?: string
  avatar?: string
  timestamp: number
}

export interface UserUpdateMessage {
  type: 'user_update'
  user_id: number
  nickname?: string
  avatar?: string
  signature?: string
  timestamp: number
}

export interface GroupMemberUpdateMessage {
  type: 'group_member_update'
  group_id: number
  user_id: number
  nickname?: string
  avatar?: string
  timestamp: number
}

// WebSocket 单例管理器
class WebSocketManager {
  private static instance: WebSocketManager | null = null
  private ws: WebSocket | null = null
  private status = ref<WebSocketStatus>('disconnected')
  private messages = ref<Message[]>([])
  private groupUpdates = ref<GroupUpdateMessage[]>([])
  private userUpdates = ref<UserUpdateMessage[]>([])
  private groupMemberUpdates = ref<GroupMemberUpdateMessage[]>([])

  private seq = 1
  private heartbeatInterval: number | null = null
  private reconnectTimeout: number | null = null
  private reconnectAttempts = 0
  private maxReconnectAttempts = 10
  private reconnectDelay = 1000
  private currentToken = ''
  private currentUserId = 0
  private wsUrl = ''

  private constructor() {
    // 监听页面可见性变化，页面隐藏时停止重连
    document.addEventListener('visibilitychange', this.handleVisibilityChange)
  }

  static getInstance(): WebSocketManager {
    if (!WebSocketManager.instance) {
      WebSocketManager.instance = new WebSocketManager()
    }
    return WebSocketManager.instance
  }

  private handleVisibilityChange = () => {
    if (document.hidden) {
      // 页面隐藏时，如果已断开，停止重连
      if (this.reconnectTimeout) {
        clearTimeout(this.reconnectTimeout)
        this.reconnectTimeout = null
      }
    } else {
      // 页面显示时，如果未连接，尝试重连
      if (this.status.value === 'disconnected' && this.currentToken) {
        this.connect(this.currentToken, this.currentUserId)
      }
    }
  }

  // 获取响应式状态（供组件使用）
  getStatus() { return this.status }
  getMessages() { return this.messages }
  getGroupUpdates() { return this.groupUpdates }
  getUserUpdates() { return this.userUpdates }
  getGroupMemberUpdates() { return this.groupMemberUpdates }

  private sendAuth = (token: string, userId: number) => {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return

    const authData = JSON.stringify({
      mid: userId,
      key: `user_${userId}`,
      room_id: '',
      platform: 'web',
      accepts: [1001, 1002, 1003]
    })

    const buffer = encodeMessage(PROTOCOL_VERSION, OP_AUTH, this.seq++, authData)
    this.ws.send(buffer)
    console.log('[WS] Auth sent')
  }

  private sendHeartbeat = () => {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) return
    const buffer = encodeMessage(PROTOCOL_VERSION, OP_HEARTBEAT, this.seq++)
    this.ws.send(buffer)
  }

  private startHeartbeat = () => {
    this.stopHeartbeat()
    this.heartbeatInterval = window.setInterval(this.sendHeartbeat, 30000)
  }

  private stopHeartbeat = () => {
    if (this.heartbeatInterval) {
      clearInterval(this.heartbeatInterval)
      this.heartbeatInterval = null
    }
  }

  connect(token: string, userId: number, url: string = 'ws://localhost:3102/sub') {
    // 如果已连接，先断开
    if (this.ws?.readyState === WebSocket.OPEN) {
      console.log('[WS] Already connected, disconnecting first')
      this.disconnect()
    }

    this.currentToken = token
    this.currentUserId = userId
    this.wsUrl = url
    this.status.value = 'connecting'

    try {
      this.ws = new WebSocket(url)
      this.ws.binaryType = 'arraybuffer'

      this.ws.onopen = () => {
        console.log('[WS] Connected')
        this.status.value = 'connected'
        this.reconnectAttempts = 0
        this.sendAuth(token, userId)
        this.startHeartbeat()
      }

      this.ws.onmessage = (event) => {
        const msg = decodeMessage(event.data)
        console.log('[WS] Received:', getOpName(msg.op), msg.seq, msg.body)

        if (msg.op === 8) {
          console.log('[WS] Auth success')
        } else if (msg.op === 3) {
          console.log('[WS] Heartbeat reply')
        } else if (msg.op === 9) {
          if (msg.body) {
            try {
              let cleanBody = msg.body.replace(/[\x00-\x08\x0B-\x0C\x0E-\x1F\x7F]/g, '').trim()
              const jsonStart = cleanBody.indexOf('{')
              if (jsonStart > 0) {
                cleanBody = cleanBody.substring(jsonStart)
              }
              const data = JSON.parse(cleanBody)
              console.log('[WS] Parsed message data:', data)

              if (data.type === 'group_update') {
                this.groupUpdates.value.push(data)
              } else if (data.type === 'user_update') {
                this.userUpdates.value.push(data)
              } else if (data.type === 'group_member_update') {
                this.groupMemberUpdates.value.push(data)
              } else {
                this.messages.value.push(data)
              }
            } catch (e) {
              console.log('[WS] Failed to parse body:', e)
            }
          }
        } else if (msg.op === OP_CHANGE_ROOM_REPLY) {
          console.log('[WS] Change room successful:', msg.body)
        }
      }

      this.ws.onclose = (event) => {
        console.log('[WS] Disconnected', { code: event.code, reason: event.reason, wasClean: event.wasClean })
        this.status.value = 'disconnected'
        this.stopHeartbeat()

        // 自动重连（带限制）
        if (this.reconnectAttempts < this.maxReconnectAttempts && !document.hidden) {
          this.reconnectAttempts++
          const delay = this.reconnectDelay * Math.pow(1.5, this.reconnectAttempts - 1)
          console.log(`[WS] Reconnecting in ${delay}ms (attempt ${this.reconnectAttempts}/${this.maxReconnectAttempts})`)
          this.reconnectTimeout = window.setTimeout(() => {
            this.connect(token, userId, url)
          }, delay)
        } else if (this.reconnectAttempts >= this.maxReconnectAttempts) {
          console.error('[WS] Max reconnect attempts reached')
          this.status.value = 'error'
        }
      }

      this.ws.onerror = (error) => {
        console.error('[WS] Error:', error)
        this.status.value = 'error'
      }
    } catch (error) {
      console.error('[WS] Connection error:', error)
      this.status.value = 'error'
    }
  }

  disconnect() {
    if (this.reconnectTimeout) {
      clearTimeout(this.reconnectTimeout)
      this.reconnectTimeout = null
    }
    this.stopHeartbeat()
    if (this.ws) {
      this.ws.close()
      this.ws = null
    }
    this.status.value = 'disconnected'
    this.reconnectAttempts = 0
  }

  send(op: number, body?: string): boolean {
    if (!this.ws || this.ws.readyState !== WebSocket.OPEN) {
      console.error('[WS] Not connected')
      return false
    }

    const buffer = encodeMessage(PROTOCOL_VERSION, op, this.seq++, body)
    this.ws.send(buffer)
    return true
  }

  changeRoom(roomId: string): boolean {
    console.log('[WS] Changing to room:', roomId)
    return this.send(OP_CHANGE_ROOM, roomId)
  }

  clearMessages() {
    this.messages.value = []
  }

  clearGroupUpdates() {
    this.groupUpdates.value = []
  }

  clearUserUpdates() {
    this.userUpdates.value = []
  }

  clearGroupMemberUpdates() {
    this.groupMemberUpdates.value = []
  }

  destroy() {
    this.disconnect()
    document.removeEventListener('visibilitychange', this.handleVisibilityChange)
    WebSocketManager.instance = null
  }
}

// 导出单例使用函数
export function useWebSocket(wsUrl: string) {
  const manager = WebSocketManager.getInstance()

  return {
    status: manager.getStatus(),
    messages: manager.getMessages(),
    groupUpdates: manager.getGroupUpdates(),
    userUpdates: manager.getUserUpdates(),
    groupMemberUpdates: manager.getGroupMemberUpdates(),
    connect: (token: string, userId: number) => manager.connect(token, userId, wsUrl),
    disconnect: () => manager.disconnect(),
    send: (op: number, body?: string) => manager.send(op, body),
    sendHeartbeat: () => manager.sendHeartbeat(),
    clearMessages: () => manager.clearMessages(),
    clearGroupUpdates: () => manager.clearGroupUpdates(),
    clearUserUpdates: () => manager.clearUserUpdates(),
    clearGroupMemberUpdates: () => manager.clearGroupMemberUpdates(),
    changeRoom: (roomId: string) => manager.changeRoom(roomId)
  }
}
