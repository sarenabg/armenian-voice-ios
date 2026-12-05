'use strict';

const crypto = require('node:crypto');

/** Used by tests. Mirrors the conditional writes of the table store. */
class MemoryStore {
  constructor() {
    this.devices = new Map();
    this.usage = new Map();
  }

  async getDevice(keyId) {
    const device = this.devices.get(keyId);
    return device ? { ...device } : null;
  }

  async createDevice(keyId, publicKey) {
    if (this.devices.has(keyId)) return false;
    this.devices.set(keyId, { keyId, publicKey, counter: 0, day: '', count: 0, version: 1 });
    return true;
  }

  async updateDevice(device) {
    const current = this.devices.get(device.keyId);
    if (!current || current.version !== device.version) return false;
    this.devices.set(device.keyId, { ...device, version: device.version + 1 });
    return true;
  }

  async takeDailySlot(name, limit) {
    const count = this.usage.get(name) || 0;
    if (!(count < limit)) return false;
    this.usage.set(name, count + 1);
    return true;
  }

  async takeGlobalSlot(day, limit) {
    return this.takeDailySlot(day, limit);
  }
}

/** Azure Table storage, reached with the Function App's managed identity. */
class TableStore {
  constructor(accountName) {
    const { TableClient } = require('@azure/data-tables');
    const { DefaultAzureCredential } = require('@azure/identity');
    const url = `https://${accountName}.table.core.windows.net`;
    this.client = new TableClient(url, 'speechdevices', new DefaultAzureCredential());
  }

  // Key IDs contain "/", which table row keys do not allow.
  static rowKey(keyId) {
    return crypto.createHash('sha256').update(keyId).digest('hex');
  }

  static isStatus(error, status) {
    return error && error.statusCode === status;
  }

  async getDevice(keyId) {
    try {
      const entity = await this.client.getEntity('device', TableStore.rowKey(keyId));
      return {
        keyId,
        publicKey: entity.publicKey,
        counter: Number(entity.counter),
        day: entity.day || '',
        count: Number(entity.count || 0),
        version: entity.etag
      };
    } catch (error) {
      if (TableStore.isStatus(error, 404)) return null;
      throw error;
    }
  }

  async createDevice(keyId, publicKey) {
    try {
      await this.client.createEntity({
        partitionKey: 'device', rowKey: TableStore.rowKey(keyId), publicKey, counter: 0, day: '', count: 0
      });
      return true;
    } catch (error) {
      if (TableStore.isStatus(error, 409)) return false;
      throw error;
    }
  }

  async updateDevice(device) {
    try {
      await this.client.updateEntity({
        partitionKey: 'device',
        rowKey: TableStore.rowKey(device.keyId),
        publicKey: device.publicKey,
        counter: device.counter,
        day: device.day,
        count: device.count
      }, 'Replace', { etag: device.version });
      return true;
    } catch (error) {
      if (TableStore.isStatus(error, 412)) return false;
      throw error;
    }
  }

  async takeGlobalSlot(day, limit) {
    return this.takeDailySlot(day, limit);
  }

  /** Counts one use of a named daily limit. `name` must be a valid table row key. */
  async takeDailySlot(name, limit) {
    for (let attempt = 0; attempt < 5; attempt += 1) {
      let entity = null;
      try {
        entity = await this.client.getEntity('usage', name);
      } catch (error) {
        if (!TableStore.isStatus(error, 404)) throw error;
      }

      try {
        // Written so a limit that is not a number refuses, instead of allowing everything.
        if (!entity) {
          if (!(limit > 0)) return false;
          await this.client.createEntity({ partitionKey: 'usage', rowKey: name, count: 1 });
          return true;
        }
        const count = Number(entity.count);
        if (!(count < limit)) return false;
        await this.client.updateEntity(
          { partitionKey: 'usage', rowKey: name, count: count + 1 }, 'Replace', { etag: entity.etag }
        );
        return true;
      } catch (error) {
        if (!TableStore.isStatus(error, 409) && !TableStore.isStatus(error, 412)) throw error;
      }
    }
    return false;
  }
}

module.exports = { MemoryStore, TableStore };
