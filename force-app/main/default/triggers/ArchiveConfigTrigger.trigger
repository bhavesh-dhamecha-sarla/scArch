trigger ArchiveConfigTrigger on Archive_Configuration__c (after insert) {
    if (Trigger.isAfter && Trigger.isInsert) {
        ArchiveConfigTriggerHandler.afterInsert(Trigger.new);
    }
}
